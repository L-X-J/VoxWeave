// Copyright (c) 2026 Xiaomi Corporation and Pingfeng Luo
// SPDX-License-Identifier: Apache-2.0
// Window geometry and speaker cache adapted from sherpa-onnx
// e7160abf500ae7e76f976c31c0fbca116f6b2af3 and shared with the Web backend.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'nemotron_ort_native.dart';
import 'pcm.dart';

const _hop = 160;
const _fft = 512;
const _speakerSlots = 8;
const _embeddingSize = 512;
const _subsampling = 8;
const _chunkLength = 340;
const _rightContext = 40;
const _fifoLength = 40;
const _cacheLength = 264;
const _cacheUpdate = 300;
const _committedFrames = _chunkLength * _subsampling;
const _windowFrames = (_chunkLength + _rightContext) * _subsampling;
const _windowSamples = (_windowFrames - 1) * _hop + 200;
const _frameBudget = _cacheLength ~/ _speakerSlots - 1;

typedef NemotronTurn = ({double start, double end, int speaker});

// Match the float32 arithmetic used by sherpa-onnx and the browser port at
// the points where cache ranking and the acoustic frontend are sensitive.
final _float32 = Float32List(1);
double _roundFloat(double value) {
  _float32[0] = value;
  return _float32[0];
}

final _preemphasis = _roundFloat(0.97);
final _boost = _roundFloat(math.log(2));
final _recencyBonus = _roundFloat(0.05);

/// Runs the official Nemotron 3 INT8 model with a 27.2-second chunk advance.
/// Invoke from the same background isolate used for native transcription.
Future<List<NemotronTurn>> diarizeNemotron(
  int sampleCount,
  ReadSamples read,
  String modelPath,
) {
  return NemotronOrtSession.use(
    modelPath,
    math.min(4, Platform.numberOfProcessors),
    (session) async {
      final cache = _SpeakerCache();
      final masks = Uint8List((sampleCount + _hop - 1) ~/ _hop);
      var offset = 0;
      while (sampleCount - offset >= _hop) {
        final available = math.min(sampleCount - offset, _windowSamples);
        final valid = available ~/ _hop;
        final frames = math.min(_windowFrames, valid + 1);
        final commit = math.min(_committedFrames, valid);
        final contextFrames = cache.length;
        // Include left FFT context and one preceding pre-emphasis sample.
        final from = math.max(0, offset - _fft ~/ 2 - 1);
        final samples = await read(from, offset + available);
        session.run(
          waveform: _prepareWindow(samples, offset - from, available, frames),
          frameCount: valid,
          context: cache.embeddings,
          contextLength: contextFrames,
          embeddingSize: _embeddingSize,
          consume: (logits, embeddings, silence) {
            final contextStart = contextFrames * _subsampling * _speakerSlots;
            if (logits.length < contextStart + commit * _speakerSlots) {
              throw StateError('Nemotron returned too few activity frames.');
            }
            for (var frame = 0; frame < commit; frame++) {
              final row = contextStart + frame * _speakerSlots;
              var active = 0;
              for (var slot = 0; slot < _speakerSlots; slot++) {
                if (logits[row + slot] > 0) active |= 1 << slot;
              }
              masks[offset ~/ _hop + frame] = active;
            }
            // Only full commits have enough lookahead to update the state.
            if (valid > commit) cache.update(embeddings, logits, silence);
          },
        );
        offset += commit * _hop;
      }
      return _getTurns(masks, sampleCount);
    },
  );
}

Float32List _prepareWindow(
  Float32List samples,
  int offset,
  int available,
  int frames,
) {
  final start = offset - _fft ~/ 2;
  final waveform = Float32List((frames - 1) * _hop + _fft);
  final end = math.min(offset + available, start + waveform.length);
  for (var index = math.max(0, start); index < end; index++) {
    final previous = index == 0 ? 0.0 : samples[index - 1];
    waveform[index - start] =
        samples[index] - _roundFloat(_preemphasis * previous);
  }
  return waveform;
}

List<int> _selectCacheFrames(Float32List probabilities, int count) {
  final stride = count + 1;
  final scores = Float32List(_speakerSlots * stride)
    ..fillRange(0, _speakerSlots * stride, double.negativeInfinity);
  final complements = Float32List(_speakerSlots);
  for (var frame = 0; frame < count; frame++) {
    final row = frame * _speakerSlots;
    var sum = 0.0;
    for (var slot = 0; slot < _speakerSlots; slot++) {
      complements[slot] = math.log(
        math.max(0.25, _roundFloat(1 - probabilities[row + slot])),
      );
      sum = _roundFloat(sum + complements[slot]);
    }
    for (var slot = 0; slot < _speakerSlots; slot++) {
      final probability = probabilities[row + slot];
      if (probability > 0.5) {
        final exclusive = _roundFloat(
          _roundFloat(math.log(probability)) - complements[slot],
        );
        scores[slot * stride + frame] = _roundFloat(exclusive + sum) + _boost;
      }
    }
  }

  int byScore(int left, int right) => scores[left] == scores[right]
      ? left.compareTo(right)
      : scores[right].compareTo(scores[left]);

  for (var slot = 0; slot < _speakerSlots; slot++) {
    final base = slot * stride;
    var positive = 0;
    for (var frame = 0; frame < count; frame++) {
      if (scores[base + frame] > 0) positive++;
    }
    for (var frame = 0; frame < count; frame++) {
      final index = base + frame;
      if (positive >= _frameBudget / 2 && scores[index] <= 0) {
        scores[index] = double.negativeInfinity;
      } else if (frame >= _cacheLength) {
        scores[index] += _recencyBonus;
      }
    }

    final order = List<int>.generate(count, (frame) => base + frame)
      ..sort(byScore);
    final weak = math.min(count, _frameBudget * 3 ~/ 2);
    for (var rank = 0; rank < weak; rank++) {
      if (rank < _frameBudget * 3 ~/ 4) scores[order[rank]] += 2 * _boost;
      scores[order[rank]] += _boost;
    }
    scores[base + count] =
        double.infinity; // Keep a silence anchor per speaker.
  }

  final order = List<int>.generate(scores.length, (index) => index)
    ..sort(byScore);
  final selected = [
    for (final index in order.take(_cacheLength))
      if (scores[index] == double.negativeInfinity) scores.length else index,
  ];
  while (selected.length < _cacheLength) {
    selected.add(scores.length);
  }
  selected.sort();
  return [
    for (final index in selected)
      if (index == scores.length) count else index % stride,
  ];
}

final class _SpeakerCache {
  Float32List embeddings = Float32List(0);
  Float32List _saved = Float32List(0);
  int _cached = 0;

  int get length => embeddings.length ~/ _embeddingSize;

  void update(Float32List encoded, Float32List logits, Float32List silence) {
    final end = length + _chunkLength;
    final fifo = end - _cached;
    if (encoded.length < end * _embeddingSize) {
      throw StateError('Nemotron returned too few speaker embeddings.');
    }
    if (fifo <= _fifoLength) {
      embeddings = encoded.sublist(0, end * _embeddingSize);
      return;
    }

    final popped = math.min(fifo, math.max(_cacheUpdate, fifo - _fifoLength));
    final candidates = _cached + popped;
    if (candidates <= _cacheLength) {
      embeddings = encoded.sublist(0, end * _embeddingSize);
      _cached = candidates;
      return;
    }
    if (logits.length < candidates * _subsampling * _speakerSlots ||
        silence.length < _embeddingSize) {
      throw StateError('Nemotron returned incomplete speaker cache state.');
    }

    final probabilities = Float32List(candidates * _speakerSlots)
      ..setAll(0, _saved);
    for (
      var frame = _saved.length ~/ _speakerSlots;
      frame < candidates;
      frame++
    ) {
      for (var sub = 0; sub < _subsampling; sub++) {
        for (var slot = 0; slot < _speakerSlots; slot++) {
          final logit =
              logits[(frame * _subsampling + sub) * _speakerSlots + slot];
          final exp = _roundFloat(math.exp(-logit.abs()));
          final probability = _roundFloat(
            (logit >= 0 ? 1 : exp) / _roundFloat(1 + exp),
          );
          probabilities[frame * _speakerSlots + slot] +=
              probability / _subsampling;
        }
      }
    }

    final selected = _selectCacheFrames(probabilities, candidates);
    _cached = _cacheLength;
    _saved = Float32List(_cacheLength * _speakerSlots);
    embeddings = Float32List(
      (_cacheLength + end - candidates) * _embeddingSize,
    );
    for (var slot = 0; slot < selected.length; slot++) {
      final frame = selected[slot];
      if (frame == candidates) {
        embeddings.setRange(
          slot * _embeddingSize,
          (slot + 1) * _embeddingSize,
          silence,
        );
      } else {
        embeddings.setRange(
          slot * _embeddingSize,
          (slot + 1) * _embeddingSize,
          encoded,
          frame * _embeddingSize,
        );
        _saved.setRange(
          slot * _speakerSlots,
          (slot + 1) * _speakerSlots,
          probabilities,
          frame * _speakerSlots,
        );
      }
    }
    embeddings.setRange(
      _cacheLength * _embeddingSize,
      embeddings.length,
      encoded,
      candidates * _embeddingSize,
    );
  }
}

List<NemotronTurn> _getTurns(Uint8List masks, int sampleCount) {
  // This matches the browser and sherpa-onnx's 200 ms / 500 ms smoothing.
  const minimumOnSamples = offlineAsrSampleRate ~/ 5;
  const minimumOffFrames = 50;
  final turns = <NemotronTurn>[];
  var speaker = 0;
  for (var slot = 0; slot < _speakerSlots; slot++) {
    final active = 1 << slot;
    final firstTurn = turns.length;
    var start = -1;
    var end = 0;

    void finishSpan() {
      if (start < 0) return;
      final begin = start * _hop;
      final stop = math.min(sampleCount, end * _hop);
      if (stop - begin >= minimumOnSamples) {
        turns.add((
          start: begin / offlineAsrSampleRate,
          end: stop / offlineAsrSampleRate,
          speaker: speaker,
        ));
      }
    }

    for (var frame = 0; frame < masks.length; frame++) {
      if (masks[frame] & active == 0) continue;
      if (start == -1 || frame - end >= minimumOffFrames) {
        finishSpan();
        start = frame;
      }
      end = frame + 1;
    }
    finishSpan();
    if (turns.length != firstTurn) speaker++;
  }
  return turns..sort((left, right) {
    final time = left.start.compareTo(right.start);
    return time == 0 ? left.speaker.compareTo(right.speaker) : time;
  });
}
