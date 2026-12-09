import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import * as fs from 'node:fs'
import { dirname, join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { setImmediate as flush } from 'node:timers/promises'

const [plan, root] = process.argv.slice(2)
const patch = fs.readFileSync(plan, 'utf8').split('\n')[0]
const observer = JSON.parse(fs.readFileSync(patch, 'utf8'))[0].insert[1]
const plugin = await import(pathToFileURL(observer.name))
process.env.DSH_HOME = join(root, '.dsh')
fs.mkdirSync(process.env.DSH_HOME)
const directory = join(process.env.DSH_HOME, 'storages/luma-usage/v1')
const current = () => JSON.parse(fs.readFileSync(join(directory, 'current.json')))
const evidence = () => fs.readFileSync(join(directory, 'events.jsonl'), 'utf8').trim().split('\n').map(JSON.parse)
const listeners = {}
let wake, dispose, pulse, unexpectedAccess = 0
let user = 'private-account-one'
const realInterval = globalThis.setInterval
globalThis.setInterval = fn => { pulse = fn; return {} }
const api = {
    async getDeviceIdentity() {
        return { userId: user, get deviceId() { unexpectedAccess++; throw Error('deviceId') } }
    },
    async *watch(signal, identity) {
        assert.equal(identity, true)
        yield { type: 'snapshot' }
        while (!signal.aborted) {
            const next = await new Promise(resolve => {
                wake = resolve
                signal.addEventListener('abort', () => resolve(null), { once: true })
            })
            if (next) yield { type: next }
        }
    }
}
const ctx = {
    deepseekAccount: new Proxy(api, { get(target, key) {
        if (!(key in target)) { unexpectedAccess++; throw Error('unexpected service method') }
        return target[key]
    } }),
    effect(fn) { dispose = fn() },
    on(name, fn) { listeners[name] = fn }
}
plugin.apply(ctx, observer.config)
globalThis.setInterval = realInterval
await flush()
const first = current().account
assert.match(first, /^[a-f0-9]{64}$/)
assert.equal(current().grantHash, createHash('sha256').update(observer.config.grant).digest('hex'))
const session = { id: 'private-session-id' }
const send = (type, seq, more = {}) => listeners['session/event'](session, { type, seq, time: 1800000000000 + seq,
    data: { turn: 1, step: 1, get content() { unexpectedAccess++; throw Error('body') }, ...more } })
function step(provider) {
    send('step/start', 1)
    send('request/header', 2, { header:{ config:{ provider } } })
}
step('deepseek-account')
send('assistant/message', 3)
await flush()
assert.equal(evidence().length, 1)
assert.deepEqual(evidence()[0], { v: 1, account: first, provider: 'deepseek-account', seq: 3,
    session: createHash('sha256').update(session.id).digest('hex'), settledMS: 1800000000003 })
step('openai')
send('assistant/message', 4)
step('deepseek-account')
user = 'private-account-two'
send('assistant/message', 5)
await flush()
assert.equal(evidence().length, 1)
wake('credentials-changed')
await flush()
const second = current().account
assert.notEqual(first, second)
send('assistant/message', 6)
step('deepseek-account')
send('assistant/attempt', 7)
await flush()
assert.deepEqual(evidence().map(row => row.seq), [3, 7])
assert.equal(evidence()[1].account, second)
listeners['deepseek-account/signed-out']()
assert.equal(current().account, null)
const now = Date.now
Date.now = () => now() + 90000
pulse()
await flush()
Date.now = now
assert.equal(current().account, second)
for (const name of ['events.jsonl', 'current.json']) {
    const path = join(directory, name)
    assert.equal(fs.statSync(path).mode & 0o777, 0o600)
    assert.doesNotMatch(fs.readFileSync(path, 'utf8'), /private-account|private-session|deviceId|content|message/)
}
fs.unlinkSync(join(dirname(patch), 'account-observer-v1'))
step('deepseek-account')
send('assistant/message', 8)
await flush()
assert.equal(evidence().length, 2)
assert.equal(unexpectedAccess, 0)
dispose()
console.log('PASS anonymous DSH identity, route/step correlation, switched or signed-out account, resume, private files and revocation.')
