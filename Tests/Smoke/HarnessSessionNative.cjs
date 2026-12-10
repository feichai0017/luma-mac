// Run through test-harness-auto-setup.sh --native using the installed Electron runtime.
const assert = require('node:assert/strict')
const { createHash, createHmac, randomUUID } = require('node:crypto')
const fs = require('node:fs')
const path = require('node:path')
const { pathToFileURL } = require('node:url')

const packages = path.resolve(path.dirname(process.execPath), '../Resources/app.asar/dsh/node_modules/@deepseek-ai')
const { Context } = require(path.join(packages, 'cordis'))
const { SessionStore } = require(path.join(packages, 'dsh-session'))
const flush = () => new Promise(resolve => setImmediate(resolve))
const accountProvider = 'deepseek-account'
const route = (provider, reason) => ({ header: { config: { provider, model: 'fixture' } }, reason })
const position = turn => ({ turn, step: 1 })
const finished = turn => ({ ...position(turn), reason: 'complete' })
const usage = { inputTokens: 7, outputTokens: 3, totalTokens: 10 }
const settlement = turn => ({ ...position(turn), stream: [{ type: 'chunk', chunk: { type: 'usage', usage } }] })

async function run() {
    const ctx = new Context()
    ctx.plugin(SessionStore)
    await flush()
    const meta = { cwd: process.cwd() }
    function start(id, provider) {
        const session = ctx.sessions.create(id, { meta })
        session.append('request/header', route(provider, 'initial'))
        return session
    }
    // Simulate attaching after the first header and reopening persisted history.
    const active = start('ongoing', accountProvider)
    const external = start('elsewhere', 'other-provider')
    const mixed = start('batch', 'other-provider')
    const resumed = ctx.sessions.create('reopened', { seed: active.snapshotEvents(), meta })
    const before = resumed.seq
    const header = resumed.requestHeader()
    assert.equal(header.config.provider, accountProvider)
    assert(Object.isFrozen(header))
    assert.equal(resumed.requestHeader(), header)
    assert.equal(resumed.seq, before)

    const salt = 'a'.repeat(64), grant = randomUUID()
    fs.writeFileSync('account-salt-v1', salt, { mode: 0o600 })
    fs.writeFileSync('desktop-account-observer-v1', grant, { mode: 0o600 })
    const observer = await import(pathToFileURL(path.resolve('observer.mjs')))
    let stop
    const identity = {
        async getDeviceIdentity() { return { userId: 'test-account' } },
        async *watch(signal) {
            yield { type: 'snapshot' }
            await new Promise(resolve => signal.addEventListener('abort', resolve, { once: true }))
        }
    }
    observer.apply({
        deepseekAccount: identity,
        on: (...args) => ctx.on(...args),
        effect(register) { stop = register() }
    }, { host: 'desktop', grant })

    try {
        await flush()
        const expected = []
        function measure(session, turn, owned) {
            const event = session.append('assistant/attempt', settlement(turn))
            if (owned) {
                expected.push([createHash('sha256').update(session.id).digest('hex'), event.seq, event.time])
            }
        }
        function step(session, turn, owned, nextProvider) {
            session.append('step/start', position(turn))
            if (nextProvider) session.append('request/header', route(nextProvider, 'change'))
            measure(session, turn, owned)
            session.append('step/end', finished(turn))
        }

        step(active, 1, true)
        step(active, 2, true)
        step(resumed, 1, true)
        step(external, 1, false)
        step(active, 3, false, 'other-provider')
        step(external, 2, true, accountProvider)
        measure(external, 2, false) // Settled after step/end.

        // DSH commits a batch atomically, then publishes each member. The folded
        // header can already contain a future route during the first callback.
        let seen
        ctx.on('session/event', (session, event) => {
            if (session.id === mixed.id && event.type === 'step/start') {
                seen = [event.seq, session.seq, session.requestHeader()?.config.provider]
            }
        }, { global: true })
        const first = mixed.seq
        mixed.append([
            ['step/start', position(1)],
            ['assistant/attempt', settlement(1)],
            ['step/end', finished(1)],
            ['request/header', route(accountProvider, 'change')]
        ])
        assert.deepEqual(seen, [first, first + 4, accountProvider])
        step(mixed, 2, true)
        await flush()

        const log = path.join(process.env.DSH_HOME, 'storages/luma-usage/v1/events-desktop.jsonl')
        const rows = fs.readFileSync(log, 'utf8').trim().split('\n').map(line => JSON.parse(line))
        const account = createHmac('sha256', salt).update('test-account').digest('hex')
        assert(rows.every(row => row.account === account && row.provider === accountProvider))
        assert.deepEqual(rows.map(row => [row.session, row.seq, row.settledMS]), expected)
        const version = require(path.join(packages, 'dsh-session/package.json')).version
        console.log(`PASS installed DSH session SDK ${version}: live and restored sessions, route changes, late settlement and batch publication.`)
    } finally {
        stop()
    }
}

run().catch(error => { console.error(error); process.exitCode = 1 })
