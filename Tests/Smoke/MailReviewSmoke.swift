import Foundation
import JavaScriptCore

// Runs the production JXA code against an in-memory Mail object graph.
// No Apple Event, network request or operation on a real email is sent.
@main
struct MailReviewSmoke {
    static func main() async throws {
        let fixture = #"""
        var req = {}, moves = [], inspections = 0;
        var ObjC = {import:function(){}, unwrap:function(x){return x}};
        var $ = {NSFileHandle:{fileHandleWithStandardInput:{readDataToEndOfFile:0}},
                 NSString:{alloc:{initWithDataEncoding:function(){return JSON.stringify(req)}}}};
        var account, inbox, trash, roots, data = [];
        function collection(dict) { return {name:function(){return Object.keys(dict)}, byName:function(k){return dict[k]}}; }
        function message(id, old, header) {
            return {id:()=>id, messageId:()=>String(id)+"@example.invalid", sender:()=>'Fixture sender',
                    mailbox:()=>inbox, subject:()=>'Fixture '+id, dateReceived:()=>{inspections++; return new Date(Date.now()-(old?40:1)*86400000)},
                    headers:{whose:()=>({content:()=>header?["<https://example.invalid/unsubscribe>"]:[]})}};
        }
        data.push(message(1,false,true), message(2,true,true));
        for(let i=3; i<=100; i++) data.push(message(i,false,false));
        data.byId=(k)=>data.find(x=>x.id()===k);
        inbox={name:()=>'INBOX',account:()=>account,mailboxes:collection({}),messages:data};
        trash={name:()=>'Trash',account:()=>account,mailboxes:collection({})};
        roots=collection({INBOX:inbox,Trash:trash});
        account={id:()=>'A', mailboxes:roots};
        var mail={accounts:{id:()=>['A'],name:()=>['Demo'],byId:(id)=>id==='A'?account:null},
                  move:(m,p)=>{if(p.to!==trash) throw Error("wrong target");moves.push(m.id())}};
        var Application = function(){return mail};
        """#
        let context = JSContext()!
        context.evaluateScript(fixture)
        context.evaluateScript(MailReviewBridge.script)
        func run(_ req: [String:Any]) throws -> MailReviewResult {
            context.setObject(req, forKeyedSubscript: "req" as NSString)
            let text = context.objectForKeyedSubscript("run")!.call(withArguments: [])!.toString()!
            return try JSONDecoder().decode(MailReviewResult.self, from: Data(text.utf8))
        }
        let accounts = try run(["command":"accounts"])
        precondition(accounts.accounts == [MailAccount(id:"A",name:"Demo")])
        let folders = try run(["command":"folders","account":"A"])
        precondition(folders.folders?.count == 2 && folders.folders?.last?.isTrash == true)
        let scan = try run(["command":"scan","account":"A","source":["INBOX"]])
        precondition(scan.inspected == 80 && scan.messages?.map(\.id) == [1])
        precondition(context.evaluateScript("inspections")!.toInt32() == 80)
        let moved = try run(["command":"move","account":"A","source":["INBOX"],"destination":["Trash"],"targets":[
            ["id":1,"mailID":"1@example.invalid"], ["id":2,"mailID":"stale"], ["id":999,"mailID":"missing"]]])
        precondition(moved.moved == [1] && moved.failed == [2,999])
        let malicious = try run(["command":"scan","account":"x');evil()//","source":["INBOX"]])
        precondition(malicious.error == "connection")
        let msg = scan.messages!.first!
        precondition(msg.webLink?.host == "example.invalid")
        func web(_ header: String) -> URL? {
            MailReviewMessage(id:1, mailID:"1", subject:"", sender:"", unsubscribe:header).webLink
        }
        precondition(web("<mailto:list@example.invalid>, <https://example.invalid/off>")?.host == "example.invalid")
        for header in ["<http://example.invalid>", "<javascript:alert(1)>", "<https://u:p@example.invalid/off>", "<https://example.invalid/off page>"] {
            precondition(web(header) == nil)
        }
        do {
            _ = try await MailReviewBridge.move(account: MailAccount(id:"A",name:"Demo"), source: MailFolder(parts:["INBOX"]),
                                                trash: MailFolder(parts:["Archive"]), selected:[msg])
            fatalError("Invalid destination was accepted")
        } catch { }
        print("PASS: fixture accounts, folder scope, recent metadata scan, 80-message bound, partial moves, stale IDs and HTTPS validation")
    }
}
