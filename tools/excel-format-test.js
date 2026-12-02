const assert = require("node:assert/strict");
const { codeFor, format } = require("../lib/viewer/excel-format.js");

const cases = [
  ["13000222", "General", "13000222"],
  ["13000222", "0", "13000222"],
  ["-13000222", "General", "-13000222"],
  ["1234.5", "General", "1234,5"],
  ["13000222", "#,##0", "13.000.222"],
  ["1234.5", "0.00", "1234,50"],
  ["1234.5", "#,##0.00", "1.234,50"],
  ["222", "00000000", "00000222"],
  ["0.125", "0%", "13%"],
  ["0.125", "0.00%", "12,50%"],
  ["1234.5", '"R$ "#,##0.00', "R$ 1.234,50"],
  ["1234.5", '[$R$-416] #,##0.00', "R$ 1.234,50"],
  ["-1234.5", '#,##0.00;[Red](#,##0.00)', "(1.234,50)"],
  ["0", '0;-0;"Sem valor"', "Sem valor"],
  ["0", ';;;', ""],
  ["12.5", '0.00" kg."', "12,50 kg."],
  ["12345678", '00\\.000\\.000', "12.345.678"],
  ["1234", "0.00E+00", "1,23E+03"],
  ["45658", "dd/mm/yyyy", "01/01/2025"],
  ["45658.5", "dd/mm/yyyy hh:mm:ss", "01/01/2025 12:00:00"],
  ["1.5", "[h]:mm:ss", "36:00:00"],
  ["12.5", '0.00" day"', "12,50 day"],
  ["12345678", "unsupported!", "12345678"],
];

for (const [value, code, expected] of cases) {
  assert.equal(format(value, code), expected, `${value} com ${code}`);
}
assert.equal(format("1", "dd/mm/yyyy", { date1904: true }), "02/01/1904");
assert.equal(codeFor(0), "General");
assert.equal(codeFor(14), "dd/mm/yyyy");
assert.equal(codeFor(164, { 164: "00000000" }), "00000000");
assert.equal(format("1234.5", codeFor(4)), "1.234,50");
console.log(`${cases.length + 5} verificações de formatos Excel passaram.`);
