const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const plugin = path.join(__dirname, "../../Sources/DailyMac/BrowserExtension");
const manifest = JSON.parse(fs.readFileSync(path.join(plugin, "manifest.json")));
assert.deepEqual(manifest.permissions, ["tabs"]);
assert.deepEqual(manifest.optional_permissions, ["browsingData"]);

class Element {
  constructor() { this.children = []; this.checked = false; this.hidden = false; }
  replaceChildren() { this.children = []; }
  append(...nodes) { this.children.push(...nodes); }
  querySelectorAll() { return this.children.flatMap(row => row.children).filter(box => box.checked); }
}
async function check(apiName) {
const elements = {};
const getElement = id => elements[id] ??= new Element();
const choices = [{value: "cache", checked: false}, {value: "history", checked: true}];
getElement("period").value = "1"; getElement("period").selectedOptions = [{textContent:"过去一小时"}];
const doc = {getElementById:getElement, createElement:()=>new Element(), querySelectorAll:()=>choices.filter(x=>x.checked)};
const tabs = [{id:1,url:"https://test.invalid/",title:"A",active:true},{id:2,url:"https://example.invalid/",title:"B"}];
let removed = [], slept = [], authorized = false;
const chrome = {
  tabs:{ query:async()=>tabs, get:async id=>tabs.find(t=>t.id===id), discard:async id=>slept.push(id) },
  permissions:{ request:async()=>authorized },
  browsingData:{ remove:async(...opts)=>removed.push(opts) }
};
  vm.runInNewContext(fs.readFileSync(path.join(plugin,"panel.js"),"utf8"),{document:doc,[apiName]:chrome});
  await new Promise(resolve=>setImmediate(resolve));
  const list=getElement("tabs");
  assert.equal(list.children[0].children[0].disabled,true);
  list.children[1].children[0].checked=true;
  tabs[1].pinned=true;
  await getElement("sleep").onclick();
  assert.deepEqual(slept,[]);
  tabs[1].pinned=false; list.children[1].children[0].checked=true;
  await getElement("sleep").onclick();
  assert.deepEqual(slept,[2]);
  getElement("review").onclick(); getElement("cancel").onclick(); await getElement("commit").onclick();
  getElement("review").onclick(); await getElement("commit").onclick();
  assert.equal(removed.length,0);
  authorized=true; getElement("review").onclick();
  choices[0].checked=true; choices[1].checked=false;
  await getElement("commit").onclick(); await getElement("commit").onclick();
  assert.equal(removed.length,1);
  assert.deepEqual(Object.keys(removed[0][1]),["history"]);
  assert(removed[0][0].since > Date.now() - 3601000);
  if (apiName === "browser") {
    getElement("review").onclick(); await getElement("commit").onclick(); assert.equal(removed.length,1);
    getElement("period").value="0"; getElement("review").onclick(); await getElement("commit").onclick();
    assert.equal(removed.length,2); assert.deepEqual(Object.keys(removed[1][1]),["cache"]);
  }
  console.log("PASS: tab eligibility, permissions, review, cancel and immutable removal scope");
}
Promise.all([check("chrome"), check("browser")]).catch(error=>{ console.error(error); process.exit(1); });
