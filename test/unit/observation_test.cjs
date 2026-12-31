"use strict";

const assert = require("node:assert/strict");
const { test } = require("node:test");
const { expectObservation } = require("../support/observation.cjs");

test("observations accept matching nested values", () => {
  expectObservation([true, { status: 200, fields: ["name"] }],
    [true, { status: 200, fields: ["name"] }], "saved result");
});

test("observations reject changed values and identify the failed check", () => {
  const expected = [true, { status: 200, fields: ["name"] }];
  for (const changed of [null, [], [false, expected[1]], [true, { ...expected[1], status: 201 }],
    [true, { status: 200, fields: [] }]]) {
    assert.throws(() => expectObservation(changed, expected, "saved result"),
      error => error.code === "ERR_ASSERTION" && error.message.includes("saved result"));
  }
});

test("custom comparisons still reject mismatches", () => {
  const near = (observed, expected) => Math.abs(observed - expected) < 1;
  expectObservation(44.2, 44, "hit target", near);
  assert.throws(() => expectObservation(46, 44, "hit target", near), { code: "ERR_ASSERTION" });
});
