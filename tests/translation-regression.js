"use strict";

const fs = require("fs");
const vm = require("vm");
const path = require("path");

const payload = path.join(__dirname, "..", "payload");
const context = vm.createContext({});
vm.runInContext(fs.readFileSync(path.join(payload, "zh-cn-catalog.js"), "utf8"), context);
const runtime = fs.readFileSync(path.join(payload, "zh-cn-runtime.js"), "utf8");
const runtimeEnd = runtime.indexOf("  function install()");
if (runtimeEnd < 0) throw new Error("Runtime install boundary was not found");
vm.runInContext(`${runtime.slice(0, runtimeEnd)}globalThis.__test = { translate };})();`, context);

const cases = [
  ["constructor", "constructor"],
  ["toString", "toString"],
  ["__proto__", "__proto__"],
  ["https://ivark.github.io/AntimatterDimensions/", "https://ivark.github.io/AntimatterDimensions/"],
  ["You have unlocked 2 Alchemy Resources.", "你已解锁 2 种炼金资源。"],
  ["You have unlocked 2 Triad Studies.", "你已解锁 2 项三元研究。"],
  ["You have completed 3 speedruns prior to this playthrough.", "在本次游玩之前，你已经完成了 3 次速通。"],
  ["Your current input will be converted to the number", "你当前的输入将转换为数字 "],
  ["Reach 3 / 6 completions in Glyph Knight.", "在 符文骑士 中达到 3 / 6 次完成。"],
  [
    "Active as long as neither of the other offline milestones (200 or 1000) are also active",
    "仅当另外两个离线里程碑（200 和 1000）均未生效时，本里程碑才会生效"
  ]
];

const failures = [];
for (const [source, expected] of cases) {
  const actual = context.__test.translate(source);
  if (actual !== expected) failures.push({ source, expected, actual });
}
if (failures.length) {
  console.error(JSON.stringify(failures, null, 2));
  process.exit(1);
}
console.log(`translation regression passed (${cases.length} cases)`);
