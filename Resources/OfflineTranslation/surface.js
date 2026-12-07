"use strict";

const numberPattern = /\p{Decimal_Number}+(?:[.,\u00a0\u202f]\p{Decimal_Number}+)*/gu;
const numbers = value => Array.from(value.matchAll(numberPattern), match => match[0]);

function checkedText(source, value) {
  const expected = JSON.stringify(numbers(source));
  let translated = value.text;
  if (value.html) {
    const doc = new DOMParser().parseFromString(translated, "text/html");
    if (doc.head.childNodes.length) return null;
    const protectedNumbers = [];
    for (const node of doc.body.childNodes) {
      if (node.nodeType === Node.TEXT_NODE) continue;
      if (node.nodeType !== Node.ELEMENT_NODE || node.localName !== "code" ||
          node.attributes.length || node.childNodes.length !== 1 || node.firstChild.nodeType !== Node.TEXT_NODE) return null;
      protectedNumbers.push(node.textContent);
    }
    if (JSON.stringify(protectedNumbers) !== expected) return null;
    translated = doc.body.textContent;
  }
  return translated.trim() && JSON.stringify(numbers(translated)) === expected ? translated : null;
}

globalThis.translateOffline = request => new Promise((resolve, reject) => {
  const worker = new Worker("/worker.js");
  worker.onmessage = ({data}) => {
    worker.terminate();
    if (!Array.isArray(data.results) || data.results.length !== request.items.length) {
      reject(new Error("Offline translation failed"));
      return;
    }
    try {
      resolve(data.results.map((value, index) => checkedText(request.items[index], value)));
    } catch (error) {
      reject(error);
    }
  };
  worker.onerror = () => { worker.terminate(); reject(new Error("Offline translation worker stopped")); };
  worker.postMessage(request);
});
