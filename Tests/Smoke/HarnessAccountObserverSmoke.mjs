import assert from 'node:assert/strict'
import { createHash, randomUUID } from 'node:crypto'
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
// Desktop and Web can be open at the same time under different logins.
const desktopGrant = randomUUID().toUpperCase()
const flag = join(dirname(patch), 'desktop-account-observer-v1')
fs.writeFileSync(flag, desktopGrant, {mode: 0o600})
const desktopListeners = {}
let disposeDesktop
const desktopApi = {
    async getDeviceIdentity() { return {userId: 'private-desktop-only'} },
    async *watch(signal) {
        yield {type: 'snapshot'}
        await new Promise(resolve => signal.addEventListener('abort',resolve,{once:true}))
    }
}
plugin.apply({
    deepseekAccount: desktopApi,
    on(name, handler) { desktopListeners[name] = handler },
    effect(fn) { disposeDesktop = fn() }
}, {host:'desktop', grant:desktopGrant})
await flush()
const desktopCurrent = JSON.parse(fs.readFileSync(join(directory, 'current-desktop.json')))
assert.match(desktopCurrent.account, /^[a-f0-9]{64}$/)
assert.notEqual(desktopCurrent.account, current().account)
assert.equal(current().account, second)
const sendDesktop = (type, seq, more = {}) => desktopListeners['session/event'](session, {type, seq, time:1800000000000+seq,
    data:{ turn:1, step:1, ...more }})
sendDesktop('step/start', 1)
sendDesktop('request/header', 2, {header:{config:{provider:'deepseek-account'}}})
sendDesktop('assistant/message', 3)
await flush()
const desktopEvents = () => fs.readFileSync(join(directory,'events-desktop.jsonl'),'utf8').trim().split('\n').map(JSON.parse)
assert.equal(desktopEvents().length,1)
assert.equal(desktopEvents()[0].account,desktopCurrent.account)
assert.equal(evidence().length,2)
fs.unlinkSync(flag)
sendDesktop('assistant/message', 4)
await flush()
assert.equal(desktopEvents().length,1)
assert.equal(current().account,second)
disposeDesktop()

// A running Desktop session may use the same folded header for many requests.
// Attaching during an already-open step does not establish its starting account.
let route = 'deepseek-account'
let readFailure = false
let batchTail
const ongoing = {
    id: 'continued-session',
    get seq() { return batchTail ?? seq },
    requestHeader() {
        if (readFailure) throw Error('header unavailable')
        return { config: { provider: route }, get tools() { unexpectedAccess++; throw Error('tools') } }
    }
}
let seq = 100, number = 0
const ongoingEvent = (type, extra = {}) => {
    const eventSeq = seq++
    listeners['session/event'](ongoing, { type, seq: eventSeq, time: 1800000000000 + eventSeq,
        data: { turn: 2, step: number, ...extra } })
    return eventSeq
}
const start = () => { number++; ongoingEvent('step/start') }
const finish = () => { const index = ongoingEvent('assistant/message'); ongoingEvent('step/end'); return index }
const replaceRoute = provider => ongoingEvent('request/header', { header: { config: { provider } } })
const expected = []
finish()
start()
expected.push([finish(), second])
route = 'openai'
start()
finish()
route = undefined
start()
finish()
route = 'deepseek-account'
start()
replaceRoute('openai')
finish()
start()
replaceRoute(undefined)
finish()
readFailure = true
start()
finish()
start()
replaceRoute('deepseek-account')
expected.push([finish(), second])
await flush()
readFailure = false
start()
user = 'private-account-three'
wake('credentials-changed')
await flush()
const third = current().account
assert.match(third, /^[a-f0-9]{64}$/)
assert.notEqual(third, second)
finish()
start()
expected.push([finish(), third])
await flush()
// Batch append exposes a header from the end of the batch before publishing
// this step's earlier events. Its eventual account route belongs to a later request.
start()
replaceRoute('openai')
finish()
batchTail = seq + 4
start()
finish()
replaceRoute('deepseek-account')
batchTail = undefined
await flush()
assert.deepEqual(evidence().slice(2).map(row => [row.seq, row.account]), expected)
assert(evidence().slice(2).every(row => row.session === createHash('sha256').update(ongoing.id).digest('hex')
    && row.settledMS === 1800000000000 + row.seq))
fs.unlinkSync(join(dirname(patch), 'account-observer-v1'))
step('deepseek-account')
send('assistant/message', 8)
await flush()
assert.equal(evidence().length, 2 + expected.length)
assert.equal(unexpectedAccess, 0)
dispose()
console.log('PASS anonymous DSH identity, continued sessions, resolved route changes, account switches, signed-out state, resume and revocation.')
