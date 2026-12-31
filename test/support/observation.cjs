"use strict";

const assert = require("node:assert/strict");
const { isDeepStrictEqual } = require("node:util");

function expectObservation(observed, expected, name, matches = isDeepStrictEqual) {
  assert(matches(observed, expected),
    name + " observed " + JSON.stringify(observed) + " expected " + JSON.stringify(expected));
}

module.exports = { expectObservation };
