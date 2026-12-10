// Cordis host extension, loaded only by a user-authorized Harness Desktop or Web profile.
import * as fs from 'node:fs'
import { createHash, createHmac, randomUUID } from 'node:crypto'
import { dirname, isAbsolute, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { homedir } from 'node:os'

export const inject = ['deepseekAccount']

const launch = dirname(fileURLToPath(import.meta.url))
const flags = fs.constants
const limit = 8 * 1024 * 1024
const hash = text => createHash('sha256').update(text, 'utf8').digest('hex')

function checkFile(fd) {
    const meta = fs.fstatSync(fd)
    if (!meta.isFile() || meta.nlink !== 1 || meta.uid !== process.getuid() || (meta.mode & 0o077)) {
        throw new Error('Unsafe observer file')
    }
    return meta.size
}

function localValue(name, expectedSize) {
    const fd = fs.openSync(join(launch, name), flags.O_RDONLY | flags.O_NOFOLLOW | flags.O_NONBLOCK)
    try {
        if (checkFile(fd) !== expectedSize) return null
        return fs.readFileSync(fd, 'utf8')
    } finally { fs.closeSync(fd) }
}

function evidenceDirectory() {
    const home = process.env.DSH_HOME || join(homedir(), '.dsh')
    if (!isAbsolute(home) || fs.realpathSync.native(home) !== resolve(home)) throw new Error('Unsafe DSH home')
    let directory = home
    for (const name of ['storages', 'luma-usage', 'v1']) {
        directory = join(directory, name)
        try { fs.mkdirSync(directory, { mode: 0o700 }) }
        catch (error) { if (error.code !== 'EEXIST') throw error }
        const info = fs.lstatSync(directory)
        if (!info.isDirectory() || info.uid !== process.getuid() || (name !== 'storages' && (info.mode & 0o077))) {
            throw new Error('Unsafe observer directory')
        }
    }
    return directory
}

function publish(directory, name, text) {
    const temp = join(directory, randomUUID())
    fs.writeFileSync(temp, text, { flag: 'wx', mode: 0o600 })
    try { fs.renameSync(temp, join(directory, name)) }
    catch (error) { fs.rmSync(temp, { force: true }); throw error }
}

function appendProof(name, record) {
    const directory = evidenceDirectory()
    const path = join(directory, name)
    const fd = fs.openSync(path, flags.O_RDWR | flags.O_APPEND | flags.O_CREAT | flags.O_NOFOLLOW | flags.O_NONBLOCK, 0o600)
    try {
        const size = checkFile(fd)
        const line = JSON.stringify(record) + '\n'
        if (size + line.length <= limit) { fs.writeSync(fd, line); return }
        const tail = Buffer.alloc(limit / 2)
        const count = fs.readSync(fd, tail, 0, tail.length, size - tail.length)
        const start = tail.indexOf(10) + 1
        publish(directory, name, tail.toString('utf8', start, count) + line)
    } finally { fs.closeSync(fd) }
}

export function apply(ctx, config) {
    if (config.host !== undefined && !['desktop', 'web'].includes(config.host)) return
    const desktop = config.host === 'desktop'
    const heartbeatFile = desktop ? 'current-desktop.json' : 'current.json'
    const eventsFile = desktop ? 'events-desktop.jsonl' : 'events.jsonl'
    const permissionFile = desktop ? 'desktop-account-observer-v1' : 'account-observer-v1'
    let stopped = false
    let account = null
    let generation = 0
    let heartbeat
    let stream
    let retry
    const sessions = new Map()

    function invalidate() {
        generation++
        account = null
        sessions.clear()
    }

    function stop() {
        stopped = true
        invalidate()
        stream?.abort()
        clearInterval(heartbeat)
        clearTimeout(retry)
    }

    function allowed() {
        if (stopped) return false
        try {
            if (typeof config.grant === 'string' && config.grant === localValue(permissionFile, 36)) return true
        } catch {}
        stop()
        return false
    }

    if (!allowed()) return
    const grantHash = hash(config.grant)
    let salt
    try { salt = localValue('account-salt-v1', 64) } catch { return }
    if (!salt) return

    async function identity() {
        const { userId } = await ctx.deepseekAccount.getDeviceIdentity()
        if (typeof userId !== 'string' && !Number.isSafeInteger(userId)) return null
        if (!String(userId).trim()) return null
        return createHmac('sha256', salt).update(String(userId), 'utf8').digest('hex')
    }

    function report() {
        if (!allowed()) return
        try {
            publish(evidenceDirectory(), heartbeatFile, JSON.stringify({ v: 1, account, observedMS: Date.now(), grantHash }))
        } catch {}
    }

    function signOut() {
        invalidate()
        report()
    }

    async function watch() {
        const controller = new AbortController()
        stream = controller
        try {
            for await (const update of ctx.deepseekAccount.watch(controller.signal, true)) {
                if (controller.signal.aborted || !allowed()) return
                if (update.type === 'credentials-changed') signOut()
                const stamp = generation
                const next = await identity()
                if (controller.signal.aborted || !allowed()) return
                if (stamp !== generation) continue
                if (account !== next) invalidate()
                account = next
                report()
            }
        } catch {}
        if (controller.signal.aborted || !allowed()) return
        signOut()
        retry = setTimeout(watch, 5000)
    }

    // Only the route, the step boundary and the final event coordinate are needed.
    // The ledger verifies the actual token measurement separately.
    async function settle(session, seq, settledMS, stamp, expected) {
        try {
            if (!allowed() || !expected || !Number.isSafeInteger(seq) || seq < 0 || !Number.isSafeInteger(settledMS) || settledMS < 1) return
            const confirmed = await identity()
            if (!allowed() || generation !== stamp || account !== expected || confirmed !== expected) return
            appendProof(eventsFile, { v: 1, account: confirmed, session, seq, settledMS, provider: 'deepseek-account' })
        } catch {}
    }

    ctx.on('session/event', (session, event) => {
        if (!account || stopped || typeof session.id !== 'string' || !session.id) return
        if (!['request/header', 'step/start', 'step/end', 'assistant/message', 'assistant/attempt'].includes(event.type)) return
        if (!allowed()) return
        const key = hash(session.id)
        let state = sessions.get(key)
        if (!state) {
            if (sessions.size >= 512) sessions.delete(sessions.keys().next().value)
            state = {}
            sessions.set(key, state)
        }
        if (event.type === 'request/header') {
            state.publishedRoute = event.data?.header?.config?.provider === 'deepseek-account'
            state.accountRoute = state.publishedRoute
        } else if (event.type === 'step/start') {
            // Harness omits a new header when the resolved request is unchanged.
            // The official folded header also works after attaching to a live session.
            // A new request/header in this step supersedes this starting route.
            state.accountRoute = false
            try {
                const tail = session.seq
                if (Number.isSafeInteger(event.seq) && Number.isSafeInteger(tail)) {
                    if (tail === event.seq + 1) {
                        state.accountRoute = session.requestHeader?.()?.config?.provider === 'deepseek-account'
                    } else if (tail > event.seq + 1) {
                        // Batch publication exposes the final fold before all its callbacks.
                        state.accountRoute = state.publishedRoute === true
                    }
                }
            } catch {}
            state.turn = event.data?.turn
            state.step = event.data?.step
            state.owner = account
        } else if (event.type === 'step/end') {
            state.owner = null
        } else if (state.accountRoute && account === state.owner && Number.isSafeInteger(state.turn) &&
                   Number.isSafeInteger(state.step) && state.turn === event.data?.turn && state.step === event.data?.step) {
            void settle(key, event.seq, event.time, generation, account)
        }
    }, { global: true })
    ctx.on('session/disposed', session => {
        if (!stopped && account && typeof session.id === 'string') sessions.delete(hash(session.id))
    }, { global: true })
    ctx.on('deepseek-account/signed-out', signOut)
    ctx.effect(() => stop)

    let tick = Date.now()
    heartbeat = setInterval(() => {
        if (!allowed()) return
        const now = Date.now()
        if (now - tick > 75000 || now < tick) {
            stream?.abort()
            clearTimeout(retry)
            signOut()
            void watch()
        } else { report() }
        tick = now
    }, 30000)
    heartbeat.unref?.()
    void watch()
}
