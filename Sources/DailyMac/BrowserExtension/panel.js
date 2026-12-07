const extensionAPI = globalThis.browser ?? globalThis.chrome;
const get = id => document.getElementById(id);
const status = message => { get("status").textContent = message; };
const labels = { cache: "缓存", history: "历史记录", cookies: "Cookie" };
let plan;
function canSleep(tab) {
  return Number.isInteger(tab.id) && !tab.active && !tab.pinned && !tab.audible &&
    !tab.discarded && tab.autoDiscardable !== false && /^https?:/.test(tab.url || "");
}
async function refresh() {
  const list = get("tabs");
  list.replaceChildren();
  for (const tab of await extensionAPI.tabs.query({currentWindow:true})) {
    const row = document.createElement("label");
    row.className = "row";
    const box = document.createElement("input");
    box.type = "checkbox"; box.value = String(tab.id); box.disabled = !canSleep(tab);
    const title = document.createElement("span");
    title.textContent = (tab.title || "未命名页面") + (tab.discarded ? " · 已休眠" : "");
    row.append(box, title);
    list.append(row);
  }
}
get("sleep").onclick = async () => {
  let completed = 0, skipped = 0;
  const ids = [...get("tabs").querySelectorAll("input:checked")].map(box => Number(box.value));
  if (!ids.length) { status("请先选择后台标签页。"); return; }
  for (const id of ids) {
    try {
      const tab = await extensionAPI.tabs.get(id);
      if (canSleep(tab)) { await extensionAPI.tabs.discard(id); completed++; }
      else { skipped++; }
    } catch { skipped++; }
  }
  status("已休眠 " + completed + " 个标签页，跳过 " + skipped + " 个。");
  await refresh();
};
get("review").onclick = () => {
  plan = undefined; get("confirm").hidden = true;
  const types = [...document.querySelectorAll(".types input:checked")].map(box => box.value);
  if (!types.length) { status("请先选择数据类型。"); return; }
  const period = get("period"), hours = Number(period.value);
  if (globalThis.browser && hours && types.includes("cache")) {
    status("Firefox 仅支持清除全部缓存。请取消勾选缓存，或将时间范围明确改为全部时间。"); return;
  }
  plan = { since: hours ? Date.now() - hours * 3600000 : 0, data: Object.fromEntries(types.map(type => [type,true])) };
  get("plan").textContent = "将清除当前配置的" + period.selectedOptions[0].textContent + "：" +
    types.map(type => labels[type]).join("、") + "。清除后不能撤销。" + (types.includes("history") ? "若历史记录已开启同步，其他设备上的历史也可能受影响。" : "") + (types.includes("cookies") ? "部分网站将需要重新登录。" : "");
  get("confirm").hidden = false;
};
get("cancel").onclick = () => { plan = undefined; get("confirm").hidden = true; };
get("commit").onclick = async () => {
  if (!plan) return;
  const confirmed = plan; plan = undefined; get("confirm").hidden = true;
  try {
    if (!await extensionAPI.permissions.request({permissions:["browsingData"]})) { status("未获得浏览器数据清理权限。"); return; }
    await extensionAPI.browsingData.remove({since:confirmed.since}, confirmed.data);
    status("浏览器已完成清理。");
  } catch (error) { status(error.message); }
};
refresh().catch(error => status(error.message));
