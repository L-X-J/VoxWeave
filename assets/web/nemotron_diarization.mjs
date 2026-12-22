// Copyright (c) 2026 Xiaomi Corporation and Pingfeng Luo
// SPDX-License-Identifier: Apache-2.0
// The window geometry, cache policy, and activity conversion are adapted from
// sherpa-onnx e7160abf500ae7e76f976c31c0fbca116f6b2af3:
// sherpa-onnx/csrc/nemotron-diarization{,-model}.cc.

const sampleRate = 16000;
const hop = 160;
const fft = 512;
const speakerSlots = 8;
const embeddingSize = 512;
const subsampling = 8;
const chunkLength = 340;
const rightContext = 40;
const fifoLength = 40;
const cacheLength = 264;
const cacheUpdate = 300;
const committedFrames = chunkLength * subsampling;
const windowFrames = (chunkLength + rightContext) * subsampling;
const windowSamples = (windowFrames - 1) * hop + 200;

const roundFloat = Math.fround;
const preemphasis = roundFloat(0.97);
const boost = roundFloat(Math.log(2));
const frameBudget = Math.floor(cacheLength / speakerSlots) - 1;

function prepareWindow(samples, offset, available, frames) {
  const start = offset - fft / 2;
  const wave = new Float32Array((frames - 1) * hop + fft);
  const end = Math.min(offset + available, start + wave.length);
  for (let index = Math.max(0, start); index < end; index++) {
    const previous = index === 0 ? 0 : samples[index - 1];
    wave[index - start] = samples[index] - roundFloat(preemphasis * previous);
  }
  return wave;
}

function selectCacheFrames(probabilities, count) {
  const stride = count + 1;
  const scores = new Float32Array(speakerSlots * stride).fill(-Infinity);
  const complements = new Float32Array(speakerSlots);
  for (let frame = 0; frame < count; frame++) {
    const row = frame * speakerSlots;
    let sum = 0;
    for (let slot = 0; slot < speakerSlots; slot++) {
      complements[slot] = Math.log(Math.max(0.25, roundFloat(1 - probabilities[row + slot])));
      sum = roundFloat(sum + complements[slot]);
    }
    for (let slot = 0; slot < speakerSlots; slot++) {
      const probability = probabilities[row + slot];
      if (probability > 0.5) {
        const exclusive = roundFloat(roundFloat(Math.log(probability)) - complements[slot]);
        scores[slot * stride + frame] = roundFloat(exclusive + sum) + boost;
      }
    }
  }

  const byScore = (left, right) => scores[left] === scores[right]
    ? left - right : scores[right] - scores[left];
  for (let slot = 0; slot < speakerSlots; slot++) {
    const base = slot * stride;
    let positive = 0;
    for (let frame = 0; frame < count; frame++) {
      if (scores[base + frame] > 0) positive++;
    }
    for (let frame = 0; frame < count; frame++) {
      const index = base + frame;
      if (positive >= frameBudget / 2 && scores[index] <= 0) {
        scores[index] = -Infinity;
      } else if (frame >= cacheLength) {
        scores[index] += roundFloat(0.05);
      }
    }
    const order = Array.from({length: count}, (_, frame) => base + frame);
    order.sort(byScore);
    const weak = Math.min(count, Math.floor(frameBudget * 3 / 2));
    for (let rank = 0; rank < weak; rank++) {
      if (rank < Math.floor(frameBudget * 3 / 4)) scores[order[rank]] += 2 * boost;
      scores[order[rank]] += boost;
    }
    // One silence anchor for each speaker, even before it is active.
    scores[base + count] = Infinity;
  }

  const selected = Array.from({length: scores.length}, (_, i) => i)
    .sort(byScore)
    .slice(0, cacheLength)
    .map((index) => scores[index] === -Infinity ? scores.length : index);
  while (selected.length < cacheLength) selected.push(scores.length);
  return selected.sort((a, b) => a - b)
    .map((index) => index === scores.length ? count : index % stride);
}

class SpeakerCache {
  embeddings = new Float32Array(0);
  saved = new Float32Array(0);
  cached = 0;

  get length() {
    return this.embeddings.length / embeddingSize;
  }

  update(embeddings, logits, silence) {
    const end = this.length + chunkLength;
    const fifo = end - this.cached;
    if (fifo <= fifoLength) {
      this.embeddings = embeddings.slice(0, end * embeddingSize);
      return;
    }

    const popped = Math.min(fifo, Math.max(cacheUpdate, fifo - fifoLength));
    const candidates = this.cached + popped;
    if (candidates <= cacheLength) {
      this.embeddings = embeddings.slice(0, end * embeddingSize);
      this.cached = candidates;
      return;
    }

    const probabilities = new Float32Array(candidates * speakerSlots);
    probabilities.set(this.saved);
    for (let frame = this.saved.length / speakerSlots; frame < candidates; frame++) {
      for (let sub = 0; sub < subsampling; sub++) {
        for (let slot = 0; slot < speakerSlots; slot++) {
          const logit = logits[(frame * subsampling + sub) * speakerSlots + slot];
          const exp = roundFloat(Math.exp(-Math.abs(logit)));
          const probability = roundFloat((logit >= 0 ? 1 : exp) / roundFloat(1 + exp));
          probabilities[frame * speakerSlots + slot] += probability / subsampling;
        }
      }
    }

    const selected = selectCacheFrames(probabilities, candidates);
    this.cached = cacheLength;
    this.saved = new Float32Array(cacheLength * speakerSlots);
    this.embeddings = new Float32Array((cacheLength + end - candidates) * embeddingSize);
    selected.forEach((frame, slot) => {
      if (frame === candidates) {
        this.embeddings.set(silence, slot * embeddingSize);
      } else {
        this.embeddings.set(embeddings.subarray(frame * embeddingSize, (frame + 1) * embeddingSize),
          slot * embeddingSize);
        this.saved.set(probabilities.subarray(frame * speakerSlots, (frame + 1) * speakerSlots),
          slot * speakerSlots);
      }
    });
    this.embeddings.set(embeddings.subarray(candidates * embeddingSize, end * embeddingSize),
      cacheLength * embeddingSize);
  }
}

function getTurns(masks, sampleCount, minDurationOn, minDurationOff) {
  const turns = [];
  let speaker = 0;
  for (let slot = 0; slot < speakerSlots; slot++) {
    const active = 1 << slot;
    const firstTurn = turns.length;
    const spans = [];
    for (let frame = 0; frame < masks.length; frame++) {
      if (!(masks[frame] & active)) continue;
      const previous = spans.at(-1);
      const maxGap = (frame - (previous?.end ?? 0)) / 100;
      if (previous && (maxGap === 0 || maxGap < minDurationOff)) {
        previous.end = frame + 1;
      } else {
        spans.push({start: frame, end: frame + 1});
      }
    }
    for (const span of spans) {
      const start = span.start * hop;
      const end = Math.min(sampleCount, span.end * hop);
      if (end > start && (end - start) / sampleRate >= minDurationOn) {
        turns.push({start: start / sampleRate, end: end / sampleRate, speaker});
      }
    }
    if (turns.length !== firstTurn) speaker++;
  }
  return turns.sort((a, b) => a.start - b.start || a.speaker - b.speaker);
}

/** Run the official sherpa Nemotron 3 INT8 export with its offline-quality profile. */
export async function diarizeNemotron(samples, modelUrl,
  {minDurationOn = 0.2, minDurationOff = 0.5} = {}) {
  const runtimeBase = new URL('ort/', import.meta.url);
  const ort = await import(new URL('ort.wasm.min.mjs', runtimeBase));
  ort.env.wasm.wasmPaths = runtimeBase.href;
  // A dedicated application worker already keeps inference off the UI thread.
  // Ordinary deployments can use the one-thread path without COOP/COEP.
  ort.env.wasm.numThreads = globalThis.crossOriginIsolated
    ? Math.min(4, globalThis.navigator?.hardwareConcurrency || 1) : 1;
  const response = await fetch(modelUrl);
  if (!response.ok || response.headers.get('content-type')?.includes('text/html')) {
    throw new Error(`Could not load the local Nemotron diarization model (HTTP ${response.status}).`);
  }
  const session = await ort.InferenceSession.create(await response.arrayBuffer(), {
    executionProviders: ['wasm'],
  });

  try {
    const cache = new SpeakerCache();
    const masks = new Uint8Array(Math.ceil(samples.length / hop));
    let offset = 0;
    while (samples.length - offset >= hop) {
      const available = Math.min(samples.length - offset, windowSamples);
      const valid = Math.floor(available / hop);
      const frames = Math.min(windowFrames, valid + 1);
      const commit = Math.min(committedFrames, valid);
      const window = prepareWindow(samples, offset, available, frames);
      const result = await session.run({
        'frontend/preemphasized': new ort.Tensor('float32', window, [1, window.length]),
        chunk_mel_length: new ort.Tensor('int64', BigInt64Array.of(BigInt(valid)), []),
        context_embeds: new ort.Tensor('float32', cache.embeddings, [1, cache.length, embeddingSize]),
        context_length: new ort.Tensor('int64', BigInt64Array.of(BigInt(cache.length)), []),
      });
      const {logits, embeds, silence} = result;
      const activity = logits.data;
      const contextStart = cache.length * subsampling * speakerSlots;
      for (let frame = 0; frame < commit; frame++) {
        const row = contextStart + frame * speakerSlots;
        let mask = 0;
        for (let slot = 0; slot < speakerSlots; slot++) {
          if (activity[row + slot] > 0) mask |= 1 << slot;
        }
        masks[offset / hop + frame] = mask;
      }
      if (valid > commit) cache.update(embeds.data, activity, silence.data);
      for (const tensor of Object.values(result)) tensor.dispose();
      offset += commit * hop;
    }
    return getTurns(masks, samples.length, minDurationOn, minDurationOff);
  } finally {
    await session.release();
  }
}

export function diarize(samples, modelDirectory, options) {
  const modelUrl = new URL('nemotron-3-diarization.int8.onnx', modelDirectory);
  return diarizeNemotron(samples, modelUrl, options);
}

globalThis.OfflineAsrNemotron = Object.freeze({diarize});
