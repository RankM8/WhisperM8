import Foundation
import AppKit

/// Transkriptions-Auslieferung des RecordingCoordinator: Whisper/Groq-Call,
/// optionales Codex-Post-Processing, Routing in Clipboard/Auto-Paste/Agent-Chat
/// und das Schreiben des Run-Reports. Aus RecordingCoordinator.swift
/// ausgelagert (Phase-2-Split); Fassade + Aufruf-API unveraendert.
extension RecordingCoordinator {
    func transcribeAndDeliver(
        audioURL: URL,
        audioDuration: TimeInterval,
        outputMode: OutputMode,
        contextBundle: TranscriptContextBundle,
        delivery: DictationDelivery = .frontApp
    ) async throws {
        guard let appState else { return }

        let provider = providerResolver()
        let model = modelResolver()
        Logger.debug("Using provider: \(provider.rawValue), model: \(model.rawValue)")

        // Zugang über denselben Gate wie das Onboarding. Anbieter ohne Key
        // (ChatGPT-Abo) bekommen "" — die Factory-Signatur bleibt, damit die
        // Tests unverändert injizieren können; `createService` ignoriert den
        // Key für `.chatgpt`.
        let resolvedKey = provider.requiresAPIKey ? (await apiKeyResolver(provider) ?? "") : ""
        // Abbruch über das ✕ der Pille, während der Schlüsselbund-Dialog offen
        // ist: der Resolver kehrt mit nil zurück. Das ist ein Abbruch, kein
        // fehlender Schlüssel. (ESC geht dann an den Dialog und lehnt ab.)
        try Task.checkCancellation()
        guard TranscriptionCredentialGate.isSatisfied(
            provider: provider,
            typedKey: resolvedKey,
            hasSavedKey: false
        ) else {
            // Schlüssel vorhanden, aber nicht lesbar: der Schlüsselbund-Dialog
            // wurde abgelehnt. Nicht in die Einstellungen schicken.
            if provider.requiresAPIKey, apiKeyStored(provider) {
                Logger.debug("ERROR: Keychain access denied for \(provider.keychainKey ?? provider.rawValue)")
                throw TranscriptionError.keychainAccessDenied
            }
            Logger.debug("ERROR: No API key found for \(provider.keychainKey ?? provider.rawValue)")
            throw TranscriptionError.missingAPIKey
        }
        let apiKey = resolvedKey
        if provider.requiresAPIKey {
            Logger.debug(" API key loaded (length: \(apiKey.count))")
        }

        let language = AppPreferences.shared.language
        Logger.debug(" Language: \(language)")

        let service = transcriberFactory(provider, model, apiKey)
        Logger.debug(" Starting transcription...")

        let rawText: String
        do {
            rawText = try await service.transcribe(
                audioURL: audioURL,
                language: language.isEmpty ? nil : language,
                audioDuration: audioDuration
            )
        } catch {
            if provider.requiresAPIKey, case TranscriptionError.apiError(statusCode: 401, _) = error {
                apiKeyRejected(provider)
            }
            throw error
        }

        // Später Abbruch (Cancel/ESC exakt beim Eintreffen der Response) soll
        // sauber im Preserve-Pfad landen statt mit gesetztem Cancel-Flag in
        // die Delivery zu laufen — dort würde `Task.sleep` im PasteService
        // alle Paste-Delays auf 0 kollabieren lassen (Cmd+V-Race).
        try Task.checkCancellation()
        // Ab hier ist die Response da: Ein Cancel darf nichts mehr abbrechen.
        isDeliveringTranscription = true

        // Auch im Fast-Modus keine Gedankenstriche (Whisper setzt gelegentlich –).
        let normalizedRawText = DashFilter.apply(TextNormalizer.normalizeTranscriptionText(rawText))

        Logger.debug(" Transcription SUCCESS! Raw length: \(rawText.count), normalized length: \(normalizedRawText.count)")

        appState.lastRawTranscription = normalizedRawText

        let postProcessingResult = try await processTranscriptIfNeeded(
            normalizedRawText,
            mode: outputMode,
            language: language,
            contextBundle: contextBundle
        )
        // LR-DIK-011: ab hier gilt EIN effektiver Kontext-Snapshot (der, den der Prompt
        // gesehen hat) für Bild-Zustellung, Report und Cleanup.
        let contextBundle = postProcessingResult.effectiveContextBundle ?? contextBundle
        let finalText = postProcessingResult.finalText

        // Ziel erst jetzt prüfen: Während Transkription und Nacharbeit kann der
        // Chat eine Rückfrage geöffnet haben oder beendet worden sein. Für
        // `.frontApp` läuft danach unverändert der bisherige Weg.
        let chatWriter = chatWriter
        let deliveryDecision = DictationDeliveryRouter.decide(
            delivery: delivery,
            text: finalText,
            chatState: { chatWriter.state(of: $0) },
            approvalPending: boardChatApprovalPending,
            boardChatShown: boardChatShown
        )
        if deliveryDecision != .frontApp {
            await deliverToChatTarget(
                decision: deliveryDecision,
                audioURL: audioURL,
                audioDuration: audioDuration,
                outputMode: outputMode,
                contextBundle: contextBundle,
                provider: provider,
                model: model,
                language: language,
                rawText: normalizedRawText,
                postProcessingResult: postProcessingResult,
                toBoardChat: delivery.target.neverSubmits
            )
            return
        }

        let autoPasteRequested = AppPreferences.shared.isAutoPasteEnabled
        var deliveryAttachments: [PasteAttachment] = []
        var deliveryErrors: [String] = []

        if autoPasteRequested {
            do {
                deliveryAttachments = try visualAttachmentDeliveryBuilder.build(
                    contextBundle: contextBundle,
                    mode: outputMode
                )
            } catch {
                let message = "Could not prepare visual attachments for paste: \(error.localizedDescription)"
                Logger.paste.error("\(message, privacy: .public)")
                deliveryErrors.append(message)
            }
        }

        pasteService.copyToClipboard(finalText)
        // Einmal in den Verlauf, mit Modus und Ziel-App. Die Schreibvorgänge
        // des Einfügens selbst (Anhänge, Zurücklegen) übergeht der Monitor.
        _ = dictationHistoryRecorder(.make(
            finalText: finalText, rawText: normalizedRawText,
            mode: outputMode, targetApp: overlayController.getPreviousApp()
        ))
        appState.lastFinalTranscription = finalText
        appState.lastTranscription = finalText

        var pasteResult = PasteDeliveryResult.notRequested

        if autoPasteRequested {
            let previousApp = overlayController.getPreviousApp()
            overlayController.hide()
            pasteResult = await pasteService.pastePayloadToActiveApp(
                PastePayload(
                    text: finalText,
                    attachments: deliveryAttachments,
                    restoreTextToClipboardAfterPaste: true
                ),
                previousApp: previousApp,
                onMissingPermission: {
                    appState.lastError = "Accessibility permission required for auto-paste"
                    overlayController.hide()
                },
                onMissingTarget: {
                    overlayController.hide()
                    // LR-DIK-007: kein Paste in eine fremde App — der Text liegt
                    // in der Zwischenablage, das sagt der Hinweis.
                    // Ein Text für beide Fälle (keine Ziel-App gemerkt bzw.
                    // Aktivierung gescheitert); `lastError` bleibt im Menü
                    // sichtbar, falls Mitteilungen nicht erlaubt sind.
                    let body = String(localized: "WhisperM8 couldn't bring the app you dictated into back to the front. Your text is on the clipboard – paste it with Cmd+V.")
                    appState.lastError = body
                    DictationNotice.post(
                        title: String(localized: "Text not inserted"),
                        body: body
                    )
                }
            )
        } else {
            overlayController.hide()
            Logger.debug(" Auto-paste disabled, text copied to clipboard only")
        }

        deliveryErrors.append(contentsOf: pasteResult.errors)
        // Vorn steht ein Antigravity-Chat, der nicht sicher ruht (WM8-142).
        if let blocked = pasteResult.blockedBy {
            deliveryErrors.append(showClipboardOnly(blocked.clipboardReason))
        }
        if pasteResult.attachmentsWithheld {
            let body = AntigravityPasteGuard.attachmentsMessage
            deliveryErrors.append(body)
            dictationNoticePoster(String(localized: "Attachments not inserted"), body)
        }
        if appState.lastError == nil, let firstError = deliveryErrors.first {
            appState.lastError = firstError
        }

        await saveRunReport(
            status: postProcessingResult.fallbackStatus ?? (postProcessingResult.errorMessage == nil ? .succeeded : .rawFallback),
            errorMessage: postProcessingResult.errorMessage,
            outputMode: outputMode,
            provider: provider,
            model: model,
            language: language,
            audioDuration: audioDuration,
            contextBundle: contextBundle,
            renderedPrompt: postProcessingResult.renderedPrompt,
            replyIntent: postProcessingResult.replyIntent,
            visualManifest: postProcessingResult.visualManifest,
            rawText: normalizedRawText,
            finalText: finalText,
            copiedToClipboard: true,
            autoPasteRequested: autoPasteRequested,
            autoPasteTextRequested: autoPasteRequested,
            autoPasteAttachmentsRequested: autoPasteRequested && !deliveryAttachments.isEmpty,
            pastedAttachmentCount: pasteResult.pastedAttachments.count,
            pasteErrors: deliveryErrors,
            deliveryAttachmentLabels: deliveryAttachments.map(\.label),
            agentProvider: postProcessingResult.agentProvider,
            agentSessionID: postProcessingResult.agentSessionID,
            agentProjectPath: postProcessingResult.agentProjectPath,
            postProcessing: postProcessingResult.postProcessing
        )

        try? FileManager.default.removeItem(at: audioURL)
        visualContextCaptureService.cleanup(contextBundle)
        // LR-DIK-019: Löschschalter gilt auch für die Paste-Kopien im Delivery-Verzeichnis.
        if AppPreferences.shared.deleteContextFilesAfterProcessing {
            visualAttachmentDeliveryBuilder.removeDeliveryCopiesLater(deliveryAttachments)
        }
    }

    func processTranscriptIfNeeded(
        _ rawText: String,
        mode: OutputMode,
        language: String,
        contextBundle: TranscriptContextBundle
    ) async throws -> PostProcessingRunResult {
        guard let appState else {
            return PostProcessingRunResult(finalText: rawText)
        }

        guard mode.usesPostProcessing else {
            return PostProcessingRunResult(finalText: rawText)
        }

        // Letzter Sweep + Live-Bundle statt des beim Stop eingefrorenen:
        // Kopien WÄHREND der Transkription (der 500-ms-Monitor läuft weiter)
        // fließen so noch in den Prompt ein. Overlay-Edits sind in den
        // Busy-Phasen gesperrt — das Live-Bundle ist also stets ein Superset
        // des eingefrorenen. Leeres Live-Bundle = Retry-Pfad (appState wurde
        // nach dem Erstlauf geleert) → dort gilt das mitgegebene Bundle.
        observeClipboardChange()
        let contextBundle = appState.contextBundle.isEmpty ? contextBundle : appState.contextBundle

        let allowedContextBundle = postProcessingService.allowedContextBundle(for: mode, capturedContext: contextBundle)
        let promptPackage = postProcessingService.promptPackage(
            rawText: rawText,
            mode: mode,
            language: language,
            contextBundle: allowedContextBundle
        )
        let renderedPrompt = promptPackage?.prompt

        appState.isTranscribing = false
        appState.isPostProcessing = true
        appState.postProcessingStatusText = promptPackage?.intent.overlayStatusText
        overlayController.update(appState: appState)

        let startedAt = Date()
        let plannedEngine = postProcessingService.plannedEngine(for: mode)
        func snapshot(
            _ outcome: TranscriptRunReport.PostProcessingSnapshot.Outcome,
            run: PostProcessingRun? = nil,
            error: Error? = nil
        ) -> TranscriptRunReport.PostProcessingSnapshot {
            TranscriptRunReport.PostProcessingSnapshot(
                outcome: outcome,
                plannedEngine: plannedEngine,
                engine: run?.engine,
                durationMs: Int(Date().timeIntervalSince(startedAt) * 1000),
                gptProfile: run?.gptProfile,
                fallbackReason: run?.fallbackReason,
                errorMessage: error?.localizedDescription
            )
        }
        func cancelledResult(_ snapshot: TranscriptRunReport.PostProcessingSnapshot) -> PostProcessingRunResult {
            Logger.transcription.info("Post-processing cancelled by user; using raw transcript without surfacing an error")
            return PostProcessingRunResult(
                finalText: rawText,
                renderedPrompt: renderedPrompt,
                replyIntent: promptPackage?.intent,
                visualManifest: promptPackage?.visualManifest,
                fallbackStatus: .rawFallback,
                effectiveContextBundle: contextBundle,
                postProcessing: snapshot
            )
        }

        // Abbruch-Merker dieses Diktats und ESC systemweit, solange die
        // Nacharbeit läuft (beim Diktat steht meist eine fremde App vorne).
        let cancelToken = PostProcessingCancelToken()
        activePostProcessingCancelToken = cancelToken
        cleanUpCancelKey.activate { [weak self] in self?.cancelPostProcessing() }
        defer {
            cleanUpCancelKey.deactivate()
            if activePostProcessingCancelToken === cancelToken { activePostProcessingCancelToken = nil }
        }

        do {
            let service = postProcessingService
            let run = try await PostProcessingCancelToken.$current.withValue(cancelToken) {
                try await service.processRun(
                    rawText: rawText,
                    mode: mode,
                    language: language,
                    contextBundle: contextBundle
                )
            }
            appState.isPostProcessing = false
            appState.postProcessingStatusText = nil
            overlayController.update(appState: appState)
            // Abbruch kam, aber ein Weg hat trotzdem noch geliefert: der
            // Nutzer hat „Abgebrochen“ gesehen, also gilt der Rohtext.
            if cancelToken.isCancelled {
                return cancelledResult(snapshot(.cancelled, run: run))
            }
            let processedText = run.text
            let postProcessingSnapshot = snapshot(run.fallbackReason == nil ? .succeeded : .fellBack, run: run)
            Logger.transcription.info(
                "dictation_postprocess_done mode=\(mode.id, privacy: .public) engine=\(run.engine?.rawValue ?? "unknown", privacy: .public) ms=\(postProcessingSnapshot.durationMs, privacy: .public) fallback=\(run.fallbackReason != nil, privacy: .public)"
            )
            let agentSession = mode.id == OutputMode.taskID ? latestTaskAgentSession() : nil
            return PostProcessingRunResult(
                finalText: TextNormalizer.normalizeTranscriptionText(processedText),
                renderedPrompt: renderedPrompt,
                replyIntent: promptPackage?.intent,
                visualManifest: promptPackage?.visualManifest,
                agentProvider: agentSession?.provider,
                agentSessionID: agentSession?.externalSessionID,
                agentProjectPath: agentSession?.projectPath,
                effectiveContextBundle: contextBundle,
                postProcessing: postProcessingSnapshot
            )
        } catch {
            appState.isPostProcessing = false
            appState.postProcessingStatusText = nil
            overlayController.update(appState: appState)

            if case PostProcessingError.userCancelled = error {
                return cancelledResult(snapshot(.cancelled))
            }
            if cancelToken.isCancelled {
                return cancelledResult(snapshot(.cancelled, error: error))
            }

            if AppPreferences.shared.fallbackToRawOnProcessingError {
                let message = error.localizedDescription
                appState.lastError = message
                Logger.transcription.error("Post-processing failed; falling back to raw: \(message)")
                let fallback = cautiousFallbackText(
                    rawText: rawText,
                    mode: mode,
                    intent: promptPackage?.intent
                )
                return PostProcessingRunResult(
                    finalText: fallback.text,
                    renderedPrompt: renderedPrompt,
                    replyIntent: promptPackage?.intent,
                    visualManifest: promptPackage?.visualManifest,
                    fallbackStatus: fallback.status,
                    errorMessage: message,
                    effectiveContextBundle: contextBundle,
                    postProcessing: snapshot(.failed, error: error)
                )
            }

            throw error
        }
    }

    func latestTaskAgentSession() -> (provider: AgentProvider, externalSessionID: String?, projectPath: String?)? {
        let projectPath = AppPreferences.shared.agentDefaultProjectPath
        do {
            let store = AgentSessionStore()
            let indexedSessions = CodexSessionIndexer().indexedSessions(limit: 20)
            try store.mergeIndexedSessions(indexedSessions)
            let latest = indexedSessions.first { URL(fileURLWithPath: $0.cwd).standardizedFileURL.path == URL(fileURLWithPath: projectPath).standardizedFileURL.path }
            return latest.map { ($0.provider, $0.externalSessionID, $0.cwd) }
        } catch {
            Logger.debug("Failed to sync task agent session: \(error.localizedDescription)")
            return nil
        }
    }

    func cautiousFallbackText(
        rawText: String,
        mode: OutputMode,
        intent: ReplyIntentKind?
    ) -> (text: String, status: TranscriptRunStatus) {
        guard intent == .agenticReply || intent == .contextAnswer else {
            return (rawText, .rawFallback)
        }

        switch mode.id {
        case OutputMode.slackID:
            return ("Ich prüfe das kurz sauber und melde mich direkt mit einer konkreten Antwort.", .cautiousFallback)
        case OutputMode.whatsappID:
            return ("Ich schau mir das kurz in Ruhe an und melde mich gleich mit einer konkreten Antwort.", .cautiousFallback)
        case OutputMode.emailID:
            return ("Ich prüfe das kurz sorgfältig und melde mich anschließend mit einer konkreten Antwort.", .cautiousFallback)
        default:
            return (rawText, .rawFallback)
        }
    }

    func saveRunReport(
        status: TranscriptRunStatus,
        errorMessage: String?,
        outputMode: OutputMode,
        provider: TranscriptionProvider,
        model: TranscriptionModel,
        language: String,
        audioDuration: TimeInterval,
        contextBundle: TranscriptContextBundle,
        renderedPrompt: String?,
        replyIntent: ReplyIntentKind?,
        visualManifest: VisualManifest?,
        rawText: String?,
        finalText: String?,
        copiedToClipboard: Bool,
        autoPasteRequested: Bool,
        autoPasteTextRequested: Bool = false,
        autoPasteAttachmentsRequested: Bool = false,
        pastedAttachmentCount: Int = 0,
        pasteErrors: [String] = [],
        deliveryAttachmentLabels: [String] = [],
        agentProvider: AgentProvider? = nil,
        agentSessionID: String? = nil,
        agentProjectPath: String? = nil,
        postProcessing: TranscriptRunReport.PostProcessingSnapshot? = nil
    ) async {
        // Statistik: zählt nur erfolgreiche Diktate, Wörter erst off-main.
        StatisticsCollectors.noteDictation(
            status: status, audioDuration: audioDuration, rawText: rawText, finalText: finalText, modeName: outputMode.name
        )
        let draft = TranscriptRunReportDraft(
            sourceAppName: contextSourceApp?.localizedName,
            sourceBundleIdentifier: contextSourceApp?.bundleIdentifier,
            status: status,
            errorMessage: errorMessage,
            mode: outputMode,
            provider: provider,
            transcriptionModel: model,
            language: language,
            audioDuration: audioDuration,
            contextBundle: contextBundle,
            renderedPrompt: renderedPrompt,
            replyIntent: replyIntent,
            visualManifest: visualManifest,
            rawTranscript: rawText,
            finalTranscript: finalText,
            copiedToClipboard: copiedToClipboard,
            autoPasteRequested: autoPasteRequested,
            autoPasteTextRequested: autoPasteTextRequested,
            autoPasteAttachmentsRequested: autoPasteAttachmentsRequested,
            pastedAttachmentCount: pastedAttachmentCount,
            pasteErrors: pasteErrors,
            deliveryAttachmentLabels: deliveryAttachmentLabels,
            agentProvider: agentProvider,
            agentSessionID: agentSessionID,
            agentProjectPath: agentProjectPath,
            postProcessing: postProcessing
        )

        // LR-DIK-017: Attachment-Kopien und Archiv-Cleanup laufen off-main. Der Aufrufer wartet
        // (await), damit das anschließende `cleanup` die Quelldateien nicht vor dem Kopieren löscht –
        // der Main Actor bleibt dabei frei.
        let store = reportStore
        let storeFiles = !AppPreferences.shared.deleteContextFilesAfterProcessing
        let result: Result<TranscriptRunReport, Error> = await Task.detached(priority: .utility) {
            Result { try store.save(draft, storeAttachmentFiles: storeFiles) }
        }.value
        switch result {
        case .success(let report):
            appState?.lastTranscriptRunReport = report
        case .failure(let error):
            Logger.debug("Failed to save transcript report: \(error.localizedDescription)")
        }
    }
}
