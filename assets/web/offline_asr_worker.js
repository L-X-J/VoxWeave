'use strict';

// The Flutter plugin packages the official Emscripten module alongside this
// package. The two official C API wrappers are scoped in a generated asset.
const runtimeDirectory = new URL('../../../sherpa_onnx_web/assets/', self.location.href);
const bindingsUrl = new URL('sherpa_browser_bindings.js', self.location.href);
const sampleRate = 16000;
const modelPaths = Object.freeze({
  segmentation: '/models/segmentation.onnx',
  embedding: '/models/embedding.onnx',
  encoder: '/models/encoder.onnx',
  decoder: '/models/decoder.onnx',
  joiner: '/models/joiner.onnx',
  tokens: '/models/tokens.txt',
  senseVoice: '/models/sensevoice.onnx',
  senseVoiceTokens: '/models/sensevoice-tokens.txt',
});

async function loadRuntime() {
  importScripts(new URL('sherpa-onnx-wasm-web.js', runtimeDirectory).href, bindingsUrl.href);
  const wasm = await self.SherpaOnnx({
    locateFile: (file) => new URL(file, runtimeDirectory).href,
  });
  wasm.FS.mkdir('/models');
  return wasm;
}

async function loadModelFiles(wasm, modelDirectory, paths) {
  await Promise.all(paths.map(async (path) => {
    const fileName = path.substring('/models/'.length);
    const url = new URL(fileName, modelDirectory);
    const response = await fetch(url);
    if (!response.ok) {
      throw new Error(`Could not load ${fileName} (HTTP ${response.status}).`);
    }
    const data = new Uint8Array(await response.arrayBuffer());
    if (data.length === 0 || response.headers.get('content-type')?.includes('text/html')) {
      throw new Error(`Invalid model file ${fileName}. Check the models directory.`);
    }
    wasm.FS.writeFile(path, data, {canOwn: true});
  }));
}

// Split at every speaker boundary. This keeps an overlap as one interval with
// both speaker IDs instead of sending the same mixed audio to ASR twice.
function prepareIntervals(turns, sampleCount) {
  const toSample = (seconds) => Math.min(sampleCount, Math.max(0, Math.round(seconds * sampleRate)));
  const events = turns.flatMap((turn) => {
    if (!Number.isFinite(turn.start) || !Number.isFinite(turn.end) || turn.speaker < 0) return [];
    const start = toSample(turn.start);
    const end = toSample(turn.end);
    return end > start ? [
      {at: start, speaker: turn.speaker, delta: 1},
      {at: end, speaker: turn.speaker, delta: -1},
    ] : [];
  });
  events.sort((a, b) => a.at - b.at || a.speaker - b.speaker);
  const active = new Map();
  const speakerIds = new Map();
  const intervals = [];
  let previousBoundary = 0;
  let index = 0;

  while (index < events.length) {
    const boundary = events[index].at;
    if (boundary > previousBoundary && active.size) {
      const ids = Array.from(active.keys(), (speaker) => speakerIds.get(speaker)).sort((a, b) => a - b);
      const previous = intervals.at(-1);
      const sameSpeakers = previous?.speakerIds.length === ids.length &&
        previous.speakerIds.every((speaker, i) => speaker === ids[i]);
      if (sameSpeakers && previous.end === previousBoundary) {
        previous.end = boundary;
      } else {
        intervals.push({start: previousBoundary, end: boundary, speakerIds: ids});
      }
    }
    while (index < events.length && events[index].at === boundary) {
      const {speaker, delta} = events[index++];
      if (delta === 1 && !speakerIds.has(speaker)) {
        speakerIds.set(speaker, speakerIds.size + 1);
      }
      const count = (active.get(speaker) ?? 0) + delta;
      if (count === 0) {
        active.delete(speaker);
      } else {
        active.set(speaker, count);
      }
    }
    previousBoundary = boundary;
  }
  return intervals;
}

function recognizeOnlineWindow(recognizer, samples, start, end) {
  const stream = recognizer.createStream();
  try {
    // Short views keep the stream's WASM input buffer bounded.
    const chunkSize = sampleRate / 10;
    for (let cursor = start; cursor < end; cursor += chunkSize) {
      stream.acceptWaveform(sampleRate, samples.subarray(cursor, Math.min(end, cursor + chunkSize)));
      while (recognizer.isReady(stream)) recognizer.decode(stream);
    }
    // Complete the final Zipformer window, as in the official examples.
    stream.acceptWaveform(sampleRate, new Float32Array(sampleRate * 0.5));
    stream.inputFinished();
    while (recognizer.isReady(stream)) recognizer.decode(stream);
    return recognizer.getResult(stream);
  } finally {
    stream.free();
  }
}

function recognizeOfflineWindow(recognizer, samples, start, end) {
  const stream = recognizer.createStream();
  try {
    stream.acceptWaveform(sampleRate, samples.subarray(start, end));
    recognizer.decode(stream);
    return recognizer.getResult(stream);
  } finally {
    stream.free();
  }
}

// Decode every part of the recording. A window gets neighboring audio for
// context, but it contributes tokens only to its own part of the timeline.
function* recognizeRecording(recognizer, recognizeWindow, samples) {
  const coreLength = 30 * sampleRate;
  const contextLength = Math.round(1.2 * sampleRate);
  for (let coreStart = 0; coreStart < samples.length; coreStart += coreLength) {
    const coreEnd = Math.min(samples.length, coreStart + coreLength);
    const readStart = Math.max(0, coreStart - contextLength);
    const readEnd = Math.min(samples.length, coreEnd + contextLength);
    const {tokens, timestamps} = recognizeWindow(recognizer, samples, readStart, readEnd);
    if (tokens.length !== timestamps.length) {
      throw new Error('The ASR model returned inconsistent token timestamps.');
    }
    for (let i = 0; i < tokens.length; i++) {
      if (!Number.isFinite(timestamps[i]) || !tokens[i]) continue;
      const at = readStart + Math.round(timestamps[i] * sampleRate);
      if (at >= coreStart && at < coreEnd) {
        yield {at, text: tokens[i]};
      }
    }
  }
}

function placeTranscription(intervals, tokens, sampleCount) {
  const segments = [];
  let intervalIndex = 0;
  let unknown = null;
  let lastUnknownToken = -Infinity;

  for (const {at, text} of tokens) {
    while (intervalIndex < intervals.length && intervals[intervalIndex].end <= at) {
      segments.push(intervals[intervalIndex++]);
      unknown = null;
    }

    const next = intervals[intervalIndex];
    if (next && next.start <= at) {
      (next.tokens ??= []).push(text);
      unknown = null;
      continue;
    }

    // Retain speech the diarizer missed, without guessing the speaker.
    const gapStart = intervals[intervalIndex - 1]?.end ?? 0;
    const gapEnd = next?.start ?? sampleCount;
    const start = Math.max(gapStart, at - Math.round(0.12 * sampleRate));
    const end = Math.min(gapEnd, at + Math.round(0.2 * sampleRate));
    if (!unknown || at - lastUnknownToken > 0.9 * sampleRate) {
      unknown = {start, end, speakerIds: [], tokens: []};
      segments.push(unknown);
    }
    unknown.end = Math.max(unknown.end, end);
    unknown.tokens.push(text);
    lastUnknownToken = at;
  }
  segments.push(...intervals.slice(intervalIndex));

  return segments.flatMap((segment) => {
    const overlap = segment.speakerIds.length > 1;
    const text = segment.tokens?.join('').replaceAll('▁', ' ').trim() ?? '';
    if (!segment.speakerIds.length && !text) return [];
    return [{
      startSeconds: segment.start / sampleRate,
      endSeconds: segment.end / sampleRate,
      speakerIds: segment.speakerIds,
      overlap,
      text: overlap && !text ? null : text,
    }];
  });
}

async function createRecognizer(wasm, modelDirectory, profile) {
  const common = {provider: 'cpu', numThreads: 1, debug: 0};
  const featConfig = {sampleRate, featureDim: 80};
  const decodingMethod = 'greedy_search';
  if (profile === 'enhanced') {
    const paths = [modelPaths.senseVoice, modelPaths.senseVoiceTokens];
    await loadModelFiles(wasm, modelDirectory, paths);
    const recognizer = self.OfflineAsrSherpa.createOfflineRecognizer(wasm, {
      featConfig,
      decodingMethod,
      modelConfig: {
        ...common,
        senseVoice: {
          model: modelPaths.senseVoice,
          language: 'zh',
          useInverseTextNormalization: 1,
        },
        tokens: modelPaths.senseVoiceTokens,
      },
    });
    paths.forEach((path) => wasm.FS.unlink(path));
    return {recognizer, recognizeWindow: recognizeOfflineWindow};
  }

  const paths = [modelPaths.encoder, modelPaths.decoder, modelPaths.joiner, modelPaths.tokens];
  await loadModelFiles(wasm, modelDirectory, paths);
  const recognizer = self.OfflineAsrSherpa.createRecognizer(wasm, {
    featConfig,
    modelConfig: {
      ...common,
      transducer: {
        encoder: modelPaths.encoder,
        decoder: modelPaths.decoder,
        joiner: modelPaths.joiner,
      },
      tokens: modelPaths.tokens,
      modelingUnit: 'cjkchar',
    },
    decodingMethod,
    enableEndpoint: 0,
  });
  paths.forEach((path) => wasm.FS.unlink(path));
  return {recognizer, recognizeWindow: recognizeOnlineWindow};
}

async function diarizeWithPyannote(wasm, samples, modelDirectory, speakerCount, clusterThreshold) {
  const diarizationPaths = [modelPaths.segmentation, modelPaths.embedding];
  await loadModelFiles(wasm, modelDirectory, diarizationPaths);
  const diarizer = self.OfflineAsrSherpa.createDiarizer(wasm, {
    segmentation: {pyannote: {model: modelPaths.segmentation, windowShiftRatio: 0.1}},
    embedding: {model: modelPaths.embedding},
    clustering: {numClusters: speakerCount ?? -1, threshold: clusterThreshold},
    minDurationOn: 0.2,
    minDurationOff: 0.5,
  });
  try {
    if (diarizer.sampleRate !== sampleRate) throw new Error('The diarization model must use 16 kHz audio.');
    return diarizer.process(samples);
  } finally {
    diarizer.free();
    diarizationPaths.forEach((path) => wasm.FS.unlink(path));
  }
}

async function analyze({
  audio, modelDirectory, speakerCount, clusterThreshold,
  profile = 'compact', speakerModel = 'pyannote',
}) {
  const samples = new Float32Array(audio);
  if (!samples.length) throw new Error('The recording contains no PCM samples.');
  for (const sample of samples) {
    if (!Number.isFinite(sample) || sample < -1 || sample > 1) {
      throw new Error('PCM samples must be finite numbers in [-1, 1].');
    }
  }
  if (profile !== 'compact' && profile !== 'enhanced') {
    throw new Error(`Unsupported recognition profile: ${profile}.`);
  }
  if (speakerModel !== 'pyannote' && speakerModel !== 'nemotron') {
    throw new Error(`Unsupported speaker model: ${speakerModel}.`);
  }

  let wasm;
  let turns;
  if (speakerModel === 'nemotron') {
    if (speakerCount != null) throw new Error('A fixed speaker count requires the Pyannote model.');
    const {diarize} = await import(new URL('nemotron_diarization.mjs', self.location.href));
    turns = await diarize(samples, modelDirectory);
    wasm = await loadRuntime();
  } else {
    wasm = await loadRuntime();
    turns = await diarizeWithPyannote(wasm, samples, modelDirectory, speakerCount, clusterThreshold);
  }
  const intervals = prepareIntervals(turns, samples.length);

  const {recognizer, recognizeWindow} = await createRecognizer(wasm, modelDirectory, profile);
  try {
    const tokens = recognizeRecording(recognizer, recognizeWindow, samples);
    const segments = placeTranscription(intervals, tokens, samples.length);
    return {durationSeconds: samples.length / sampleRate, speakerModel, segments};
  } finally {
    recognizer.free();
  }
}

self.onmessage = async ({data}) => {
  try {
    self.postMessage(JSON.stringify(await analyze(data)));
  } catch (error) {
    self.postMessage(JSON.stringify({error: error instanceof Error ? error.message : String(error)}));
  }
};
