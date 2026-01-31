#!/usr/bin/env node

/**
 * Usage:
 * node add-xcstrings.js exercises.json Localizable.xcstrings
 * node add-xcstrings.js exercises.json Localizable.xcstrings output.xcstrings
 */

const fs = require("fs");
const path = require("path");

const [,, jsonPath, inputPath, outputPathArg] = process.argv;

if (!jsonPath || !inputPath) {
  console.error("Usage: node add-xcstrings.js <jsonPath> <input.xcstrings> [output.xcstrings]");
  process.exit(1);
}

const outputPath =
  outputPathArg ||
  inputPath.replace(/\.xcstrings$/, ".generated.xcstrings");

function makeEntry(name) {
  return {
    localizations: {
      en: {
        stringUnit: {
          state: "new",
          value: name
        }
      }
    }
  };
}

try {
  const exercises = JSON.parse(fs.readFileSync(jsonPath, "utf8"));
  const catalog = JSON.parse(fs.readFileSync(inputPath, "utf8"));

  if (!Array.isArray(exercises)) {
    throw new Error("Input JSON must be an array");
  }

  const result = structuredClone(catalog); // don't mutate original

  if (!result.strings) {
    result.strings = {};
  }

  const names = exercises.map(e => e.name).filter(Boolean);

  let added = 0;

  for (const name of names) {
    if (!result.strings[name]) {
      result.strings[name] = makeEntry(name);
      added++;
    }
  }

  // sort for clean diffs
  result.strings = Object.fromEntries(
    Object.entries(result.strings).sort(([a], [b]) => a.localeCompare(b))
  );

  fs.writeFileSync(outputPath, JSON.stringify(result, null, 2) + "\n");

  console.log(`Added ${added} new keys`);
  console.log(`Wrote → ${outputPath}`);
} catch (err) {
  console.error(err.message);
  process.exit(1);
}
