const test = require("node:test");
const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");
const filename = require.resolve("../docs/assets/handbook.js");

function element() {
  return {
    children: [],
    append(...nodes) { this.children.push(...nodes); },
    before(wrapper) { this.wrapper = wrapper; },
    setAttribute(key, value) { this[key] = value; },
    removeAttribute(key) { delete this[key]; },
    addEventListener(key, callback) { this[key] = callback; },
  };
}

function render(enabled = true) {
  const details = {};
  const contents = { hidden: true, querySelector: () => details };
  const toc = element();
  const small = Object.assign(element(), { matches: false });
  const headings = ["安装", "卸载"].map((id, i) => ({
    id, textContent: id, top: i * 200, getBoundingClientRect() { return this; },
  }));
  const table = Object.assign(element(), { querySelector: () => ({ textContent: "参数" }) });
  const pre = Object.assign(element(), {
    closest: () => null, classList: { contains: () => enabled }, textContent: "  dm8  \n",
  });
  const article = { querySelectorAll: key => ({
    "h2[id]": enabled ? headings : [], table: [table], pre: [pre],
  })[key] };
  const clipboard = { async writeText(value) { this.text = value; } };
  const events = {};
  const context = {
    document: {
      querySelector: key => ({ article, ".contents": contents, "#toc": toc })[key],
      createElement: element,
    },
    matchMedia: () => small,
    addEventListener: (key, callback) => { events[key] = callback; },
    navigator: enabled ? { clipboard } : {},
    setTimeout: callback => { events.reset = callback; },
    clearTimeout() {},
  };
  vm.runInNewContext(fs.readFileSync(filename, "utf8"), context, { filename });
  return { contents, toc, headings, details, small, table, events, clipboard, bar: pre.wrapper.children[0] };
}

test("目录跟随滚动，窄屏点击后收起", () => {
  const { contents, toc, headings, details, small, events } = render();
  assert.equal(contents.hidden, false);
  assert.equal(details.open, true);
  const [first, second] = toc.children;
  assert.equal(first.href, "#" + encodeURIComponent("安装"));
  assert.equal(first["aria-current"], "location");
  headings[1].top = 80;
  events.scroll();
  assert.equal(first["aria-current"], undefined);
  assert.equal(second["aria-current"], "location");
  toc.click();
  assert.equal(details.open, true);
  small.matches = true;
  small.change();
  assert.equal(details.open, false);
  details.open = true;
  toc.click();
  assert.equal(details.open, false);
});

test("表格标签、复制成功和剪贴板拒绝", async () => {
  const { table, bar, clipboard, events } = render();
  assert.equal(table.wrapper["aria-label"], "参数表");
  assert.equal(table.wrapper.children[0], table);
  const [label, button] = bar.children;
  assert.equal(label.textContent, "Shell");
  await button.click();
  assert.equal(clipboard.text, "  dm8");
  assert.equal(button.textContent, "已复制");
  events.reset();
  assert.equal(button.textContent, "复制");
  clipboard.writeText = async () => { throw Error("denied"); };
  await button.click();
  assert.equal(button.textContent, "请手动复制");
});

test("无标题及剪贴板时隐藏目录和复制按钮", () => {
  const { contents, bar } = render(false);
  assert.equal(contents.hidden, true);
  assert.equal(bar.children.length, 1);
  assert.equal(bar.children[0].textContent, "终端输出");
});
