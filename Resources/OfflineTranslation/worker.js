/* Model configuration follows the Firefox translation worker (MPL-2.0).
 * Source snapshot and licenses are listed in NOTICES.txt. */
"use strict";
importScripts("/bergamot.js", "/fzstd.js");

const numberPattern = /\p{Decimal_Number}+(?:[.,\u00a0\u202f]\p{Decimal_Number}+)*/gu;
const numbers = value => JSON.stringify(Array.from(value.matchAll(numberPattern), match => match[0]));
const protect = text => text.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;")
  .replace(numberPattern, value => "<code>" + value + "</code>");

async function digest(bytes) {
  return Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", bytes)),
    byte => byte.toString(16).padStart(2, "0")).join("");
}

async function readAsset(type, asset) {
  const response = await fetch("/" + type + ".zst", {cache: "no-store"});
  if (!response.ok) throw new Error("Cannot read translation asset");
  const packed = new Uint8Array(await response.arrayBuffer());
  if (packed.byteLength !== asset.bytes || asset.decodedBytes <= 0 || asset.decodedBytes > 64 * 1024 * 1024)
    throw new Error("Invalid translation asset size");
  if (await digest(packed) !== asset.sha256) throw new Error("Invalid packed translation asset");
  const decoded = fzstd.decompress(packed);
  if (decoded.byteLength !== asset.decodedBytes) throw new Error("Unexpected decoded size");
  if (await digest(decoded) !== asset.decodedSHA256) throw new Error("Invalid translation asset");
  return decoded;
}

function engine(bytes) {
  return new Promise((resolve, reject) => {
    const runtime = loadBergamot({
      INITIAL_MEMORY: 41943040,
      wasmBinary: bytes,
      print() {},
      printErr() {},
      onAbort() { reject(new Error("Translation engine stopped")); },
      onRuntimeInitialized: async () => { await Promise.resolve(); resolve(runtime); },
    });
  });
}

async function translationModel(runtime, language, target, assets) {
  const memory = {};
  for (const [type, asset] of Object.entries(assets)) {
    const bytes = await readAsset(type, asset);
    const aligned = new runtime.AlignedMemory(bytes.byteLength, type === "model" ? 256 : 64);
    aligned.getByteArrayView().set(bytes);
    memory[type] = aligned;
  }
  const vocabularies = new runtime.AlignedMemoryList();
  if (memory.vocab) vocabularies.push_back(memory.vocab);
  else { vocabularies.push_back(memory.srcvocab); vocabularies.push_back(memory.trgvocab); }
  const options = {
    "beam-size": 1, normalize: "1.0", "word-penalty": 0, "max-length-break": 128,
    "mini-batch-words": 1024, workspace: 128, "max-length-factor": "2.0", "skip-cost": true,
    "cpu-threads": 0, quiet: true, "quiet-translation": true, "gemm-precision": "int8shiftAlphaAll",
    alignment: "soft",
  };
  const config = "\n" + Object.entries(options).map(([key, value]) => "            " + key + ": " + value).join("\n") + "\n            ";
  return new runtime.TranslationModel(language, target, config, memory.model, memory.lex, vocabularies, null);
}

function translate(runtime, service, model, items, html) {
  const inputs = new runtime.VectorString();
  const options = new runtime.VectorResponseOptions();
  let responses;
  try {
    for (const text of items) {
      inputs.push_back(text);
      options.push_back({alignment: true, qualityScores: false, html});
    }
    responses = service.translate(model, inputs, options);
    if (responses.size() !== items.length) throw new Error("Incomplete translation");
    return Array.from({length: responses.size()}, (_, index) => responses.get(index).getTranslatedText());
  } finally {
    responses?.delete();
    inputs.delete();
    options.delete();
  }
}

onmessage = async ({data}) => {
  try {
    const runtime = await engine(await readAsset("engine", data.engine));
    const model = await translationModel(runtime, data.language, data.target, data.assets);
    const service = new runtime.BlockingService({cacheSize: 0});
    try {
      const results = translate(runtime, service, model, data.items, false).map(text => ({text, html: false}));
      const retry = data.items.flatMap((text, index) => numbers(text) === numbers(results[index].text) ? [] : [index]);
      if (retry.length) {
        const repaired = translate(runtime, service, model, retry.map(index => protect(data.items[index])), true);
        for (const [i, index] of retry.entries()) results[index] = {text: repaired[i], html: true};
      }
      postMessage({results});
    } finally {
      service.delete();
      model.delete();
    }
  } catch {
    postMessage({failed: true});
  }
};
