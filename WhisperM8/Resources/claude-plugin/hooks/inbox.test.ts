import { describe, expect, mock, test } from 'claude-code/testing'
import type { On } from 'claude-code'

// Tests der direkten Nachrichten an Chats der Claude-Desktop-App. Werden nicht ausgeliefert.

type Reply = { state: string; id?: string; text?: string }
type World = { id: string; sessions: string[]; clock: ReturnType<typeof mock.clock>; argv: string[]; prompts: { text: string; wait?: boolean; asUser?: boolean }[] }

/** Engine unter der Mod: `chats inbox --wait` liefert der Reihe nach diese Antworten, danach `off`. */
const world = (on: On, replies: Reply[], opts: { env?: Record<string, string>; drops?: number; onPrompt?: () => void; onWait?: () => void; ackFails?: number } = {}): World => {
  const clock = mock.clock(on, { now: 0 })
  const seen: World = { id: 'alt', sessions: [], clock, argv: [], prompts: [] }
  let drops = opts.drops ?? 0
  let ackFails = opts.ackFails ?? 0
  on('session.start', (_$, e) => ({ cwd: e.cwd }))
  on('session.end', () => ({}) as never)
  on('session.id', () => ({ value: seen.id }) as never)
  mock.env(on, { HOME: '/home', CLAUDE_CODE_ENTRYPOINT: 'claude-desktop', ...opts.env })
  on('process.run', (_$, e) => {
    const args = e.argv.slice(3).join(' ').replace(/ --session (\S*)$/, (_all, id: string) => { seen.sessions.push(id); return '' })
    if (e.argv[2] === 'inbox') seen.argv.push(args)
    let reply: Reply = { state: 'off' }
    if (args === '--wait') { reply = replies.shift() ?? reply; opts.onWait?.() }
    else if (args.startsWith('--ack')) reply = { state: ackFails-- > 0 ? 'fehler' : 'acknowledged' }
    else if (args.startsWith('--reject')) reply = { state: 'rejected' }
    return { value: { exitCode: 0, stdout: JSON.stringify(reply), stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })
  on('tool.call', () => ({ result: '' }) as never)
  on('prompt.submit', (_$, e) => {
    seen.prompts.push({ text: e.text, wait: (e as { wait?: boolean }).wait, asUser: (e as { origin?: { asUser?: boolean } }).origin?.asUser })
    opts.onPrompt?.()
    return drops-- > 0 ? ({ drop: 'nein' } as never) : { text: e.text }
  })
  return seen
}

const settle = async () => { for (let i = 0; i < 30; i += 1) await new Promise(resolve => setTimeout(resolve, 0)) }
const start = { cwd: '/tmp', surface: 'desktop', isInteractive: true } as const
const message = (id: string, text = id): Reply => ({ state: 'message', id, text })

describe('Direkte Nachrichten an einen Desktop-Chat', () => {
  test('eine Nachricht nach der anderen: abgeben, dann quittieren', async ($, on) => {
    const seen = world(on, [message('A', 'eins'), { state: 'empty' }, message('B', 'zwei')])
    await $.session.start(start)
    await settle()
    expect(seen.prompts.map(p => p.text)).toEqual(['eins', 'zwei'])
    expect(seen.prompts.every(p => p.wait === false && p.asUser !== true)).toBe(true)
    expect(seen.argv).toEqual(['--wait', '--ack A', '--wait', '--wait', '--ack B', '--wait'])
  })

  test('ausgeschaltet: ein Blick alle fünf Minuten, danach geht es von selbst weiter', async ($, on) => {
    const seen = world(on, [{ state: 'off' }, message('A')])
    await $.session.start(start)
    await settle()
    await seen.clock.advance(60_000)
    await settle()
    expect(seen.argv).toEqual(['--wait'])
    await seen.clock.advance(5 * 60_000)
    await settle()
    expect(seen.prompts.map(p => p.text)).toEqual(['A'])
  })

  test('ist WhisperM8 kurz weg, geht es danach weiter', async ($, on) => {
    const seen = world(on, [{ state: 'kaputt' }, { state: 'kaputt' }, message('A')])
    await $.session.start(start)
    await settle()
    for (let i = 0; i < 3; i += 1) { await seen.clock.advance(20_000); await settle() }
    expect(seen.prompts.map(p => p.text)).toEqual(['A'])
  })

  test('verworfen heißt nie quittiert', async ($, on) => {
    const seen = world(on, [message('A')], { drops: 1 })
    await $.session.start(start)
    await settle()
    expect(seen.argv).toContain('--reject A')
    expect(seen.argv).not.toContain('--ack A')
  })

  test('eine Quittung, die scheitert, wird wiederholt, die Nachricht nicht', async ($, on) => {
    const seen = world(on, [message('A')], { ackFails: 2 })
    await $.session.start(start)
    await settle()
    for (let i = 0; i < 3; i += 1) { await seen.clock.advance(10_000); await settle() }
    expect(seen.prompts.length).toBe(1)
    expect(seen.argv.filter(a => a === '--ack A').length).toBe(3)
  })

  test('nach /clear geht nichts von der alten Unterhaltung in die neue', async ($, on) => {
    // Während des Wartens wechselt die Unterhaltung; die Antwort galt noch der alten.
    const seen: World = world(on, [message('A')], { onWait: () => { seen.id = 'neu' } })
    await $.session.start(start)
    await settle()
    expect(seen.prompts).toEqual([])
    expect(seen.argv).not.toContain('--ack A')
    expect(seen.sessions).toEqual(['alt', 'neu'])
  })

  test('im Terminal und in Chats von WhisperM8 läuft nichts', async ($, on) => {
    const seen = world(on, [message('A')], { env: { CLAUDE_CODE_ENTRYPOINT: 'cli' } })
    await $.session.start({ ...start, surface: 'terminal' })
    await settle()
    expect(seen.argv.length).toBe(0)
  })
})
