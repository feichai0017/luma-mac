import Foundation

@_silgen_name("luma_fixture_endpoint") func fixtureEndpoint() -> UnsafeRawPointer
@_silgen_name("luma_fixture_matches") func matches(_ fd:Int32,_ kind:Int32) -> Int32

@_silgen_name("luma_fixture_offer") func offer(_ fd:Int32,_ variant:Int32)
@_silgen_name("luma_fixture_expire") func expire()
@main struct ProtectionSmoke {
    static func main() throws {
        let temp = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let file = temp.appending(path:"synthetic-executable")
        // Deliberately non-runnable data with a Mach-O magic value.
        let bytes = Data([0xcf,0xfa,0xed,0xfe]) + Data(repeating:0x42,count:1024)
        try bytes.write(to:file); guard chmod(file.path,0o700) == 0 else { fatalError() }
        let evidence = try ProtectionEvidence.open(file)
        let endpoint = Unmanaged<NSXPCListenerEndpoint>.fromOpaque(fixtureEndpoint()).takeRetainedValue()
        let connection = NSXPCConnection(listenerEndpoint:endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with:ProtectionIPC.self)
        connection.resume()
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in fatalError("anonymous XPC failed: " + error.localizedDescription) } as! ProtectionIPC
        func wait(_ work: (@escaping () -> Void) -> Void) {
            let ready = DispatchSemaphore(value:0); work { ready.signal() }
            precondition(ready.wait(timeout:.now()+5) == .success)
        }
        func add(_ expected: Data,_ answer:Bool) {
            wait { done in proxy.addEvidence(evidence.file,digest:expected) { ok in precondition(ok == answer); done() } }
        }
        add(Data(repeating:0,count:32),false); add(evidence.digest,true); add(evidence.digest,true)
        wait { done in proxy.status { state,_,_,count,_ in precondition(state == 0 && count == 1); done() } }
        precondition(matches(evidence.file.fileDescriptor,0) == 1)
        for k in 1...4 { precondition(matches(evidence.file.fileDescriptor,Int32(k)) == 0) }
        let sameName = temp.appending(path:"old")
        try FileManager.default.moveItem(at:file,to:sameName); try bytes.write(to:file); _ = chmod(file.path,0o700)
        let replacement = try ProtectionEvidence.open(file)
        precondition(!evidence.unchanged && matches(replacement.file.fileDescriptor,0) == 0)
        wait { done in proxy.clear { ok in precondition(ok); done() } }
        wait { done in proxy.status { _,_,_,count,_ in precondition(count == 0); done() } }
        wait { done in proxy.armSelfTest(replacement.file, digest: replacement.digest) { ok in precondition(ok); done() } }
        precondition(matches(replacement.file.fileDescriptor, 0) == 1)
        wait { done in proxy.armSelfTest(replacement.file, digest: replacement.digest) { ok in precondition(!ok); done() } }
        let expiry = Date().addingTimeInterval(6)
        while matches(replacement.file.fileDescriptor, 0) == 1 && Date() < expiry { Thread.sleep(forTimeInterval: 0.1) }
        precondition(matches(replacement.file.fileDescriptor, 0) == 0)
        print("PASS temporary protection self-test rule expired without clearing other rules")
        func poll(_ enable:Bool) -> (Data,UInt64,Bool) {
            var answer = (Data(),UInt64(0),false)
            wait { done in proxy.takeCandidate(enable) { data,dropped,subscribed in
                answer = (data,dropped,subscribed); done()
            }}
            return answer
        }
        offer(replacement.file.fileDescriptor,0)
        let initial = poll(true)
        precondition(initial.0.isEmpty && initial.2)
        for ignore in 1...3 { offer(replacement.file.fileDescriptor,Int32(ignore)) }
        precondition(poll(true).0.isEmpty)
        offer(replacement.file.fileDescriptor,0); offer(replacement.file.fileDescriptor,0)
        let observed = try JSONDecoder().decode(ProtectionExecObservation.self,from:poll(true).0)
        precondition(observed.matches(replacement) && !observed.matches(evidence))
        precondition(poll(true).0.isEmpty)
        var files = [ProtectionEvidence]()
        for i in 0..<10 {
            let other = temp.appending(path:"item" + String(i))
            try bytes.write(to:other); _ = chmod(other.path,0o700)
            let opened = try ProtectionEvidence.open(other)
            files.append(opened); offer(opened.file.fileDescriptor,0)
        }
        let first = poll(true)
        precondition(first.1 == 2 && !first.0.isEmpty)
        expire()
        precondition(poll(true).0.isEmpty)
        offer(replacement.file.fileDescriptor,0); _ = poll(false)
        precondition(poll(true).0.isEmpty)
        connection.invalidate()
        print("PASS anonymous XPC: Swift ↔ Objective-C selectors and file descriptors, digest, identity, owner, platform, deadlines, replacement, idempotent rules, clearing, opt-in EXEC notifications, signed/system exclusions, queue limits and expiry")
    }
}
