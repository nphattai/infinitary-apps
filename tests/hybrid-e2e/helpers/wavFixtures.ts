import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { VOICE_CLIP_MAX_SAMPLES, voiceClipSchema } from "@shared/voice";
import { WHISPER_SAMPLE_RATE } from "@shared/voiceRecognizer";

export const VOICE_SILENCE_RMS_THRESHOLD = 0.006;
export const VOICE_MIN_HOLD_SECONDS = 0.4;
export const VOICE_MIN_HOLD_SAMPLES = Math.round(VOICE_MIN_HOLD_SECONDS * WHISPER_SAMPLE_RATE);
export const VOICE_MAX_CAPTURE_SECONDS = 120;
export const VOICE_MAX_CAPTURE_SAMPLES = VOICE_MAX_CAPTURE_SECONDS * WHISPER_SAMPLE_RATE;
export const VOICE_OVER_CAP_FRAMES = VOICE_CLIP_MAX_SAMPLES + 160;

export type WavSampleFormat = "f32" | "i16";
export type WavChannels = 1 | 2;

export type WavBuildOptions = {
  sampleRate: number;
  channels: WavChannels;
  format: WavSampleFormat;
  samples: Float32Array | [Float32Array, Float32Array];
};

export type ParsedWavResult = {
  sampleRate: number;
  channels: WavChannels;
  format: WavSampleFormat;
  bitsPerSample: 16 | 32;
  frameCount: number;
  rawMono: Float32Array;
  mono16k: Float32Array;
  rms: number;
};

export type WavPresetId =
  | "speech_tone_48k_stereo"
  | "speech_tone_16k_mono"
  | "silence_sub_threshold"
  | "silence_above_threshold"
  | "short_hold_250ms"
  | "long_clip_120s_boundary"
  | "asymmetric_stereo_48k";

export type WavPresetSpec = {
  readonly id: WavPresetId;
  readonly filename: string;
  readonly sampleRate: number;
  readonly channels: WavChannels;
  readonly format: WavSampleFormat;
  readonly durationSeconds: number;
  readonly expectedRms: number;
  readonly expectedMono16kFrames: number;
  readonly expectedSilent: boolean;
};

const RIFF_HEADER_BYTES = 44;

const PRESET_ROWS: ReadonlyArray<
  readonly [WavPresetId, number, WavChannels, WavSampleFormat, number, number, boolean]
> = [
  ["speech_tone_48k_stereo", 48_000, 2, "f32", 1.0, 0.25 / Math.SQRT2, false],
  ["speech_tone_16k_mono", WHISPER_SAMPLE_RATE, 1, "f32", 1.0, 0.25 / Math.SQRT2, false],
  ["silence_sub_threshold", 48_000, 1, "f32", 1.0, 0.005 / Math.SQRT2, true],
  ["silence_above_threshold", 48_000, 1, "f32", 1.0, 0.012 / Math.SQRT2, false],
  ["short_hold_250ms", WHISPER_SAMPLE_RATE, 1, "f32", 0.25, 0.25 / Math.SQRT2, false],
  [
    "long_clip_120s_boundary",
    WHISPER_SAMPLE_RATE,
    1,
    "f32",
    VOICE_MAX_CAPTURE_SECONDS,
    0.2 / Math.SQRT2,
    false,
  ],
  ["asymmetric_stereo_48k", 48_000, 2, "i16", 0.6, 0.15 / Math.SQRT2, false],
];

export const WAV_PRESET_SPECS = Object.fromEntries(
  PRESET_ROWS.map(
    ([id, sampleRate, channels, format, durationSeconds, expectedRms, expectedSilent]) => [
      id,
      {
        id,
        filename: `${id}.wav`,
        sampleRate,
        channels,
        format,
        durationSeconds,
        expectedRms,
        expectedMono16kFrames: Math.round(durationSeconds * WHISPER_SAMPLE_RATE),
        expectedSilent,
      } satisfies WavPresetSpec,
    ],
  ),
) as Readonly<Record<WavPresetId, WavPresetSpec>>;

export const WAV_PRESET_IDS = Object.keys(WAV_PRESET_SPECS) as WavPresetId[];

function clampSample(value: number): number {
  return value > 1 ? 1 : value < -1 ? -1 : value;
}

export function generateSineWave(options: {
  sampleRate: number;
  frequencyHz: number;
  amplitude: number;
  frameCount: number;
}): Float32Array {
  const { sampleRate, frequencyHz, amplitude, frameCount } = options;
  const out = new Float32Array(frameCount);
  const angular = (2 * Math.PI * frequencyHz) / sampleRate;
  for (let i = 0; i < frameCount; i += 1) {
    out[i] = amplitude * Math.sin(angular * i);
  }
  return out;
}

export function computeRms(samples: Float32Array): number {
  if (samples.length === 0) return 0;
  let sumSquares = 0;
  for (let i = 0; i < samples.length; i += 1) {
    const sample = samples[i] ?? 0;
    sumSquares += sample * sample;
  }
  return Math.sqrt(sumSquares / samples.length);
}

export function isClipSilent(
  samples: Float32Array,
  threshold = VOICE_SILENCE_RMS_THRESHOLD,
): boolean {
  return samples.length === 0 || computeRms(samples) < threshold;
}

export function resampleLinear(
  input: Float32Array,
  inputRate: number,
  outputRate: number,
): Float32Array {
  if (inputRate <= 0 || outputRate <= 0) {
    throw new Error(`Invalid sample rates for resampling: ${inputRate} -> ${outputRate}`);
  }
  if (inputRate === outputRate) return new Float32Array(input);
  const ratio = inputRate / outputRate;
  const outLength = Math.round(input.length / ratio);
  const out = new Float32Array(outLength);
  for (let i = 0; i < outLength; i += 1) {
    const pos = i * ratio;
    const idx = Math.floor(pos);
    const frac = pos - idx;
    const a = input[idx] ?? 0;
    const b = input[idx + 1] ?? a;
    out[i] = a + (b - a) * frac;
  }
  return out;
}

export function buildWavBuffer(options: WavBuildOptions): Buffer {
  const { sampleRate, channels, format, samples } = options;
  if (!Number.isInteger(sampleRate) || sampleRate <= 0) {
    throw new Error(`Invalid WAV sampleRate: ${sampleRate}`);
  }

  let left: Float32Array;
  let right: Float32Array | undefined;
  if (channels === 1) {
    if (Array.isArray(samples)) throw new Error("Mono WAV expects a single Float32Array");
    left = samples;
  } else if (Array.isArray(samples)) {
    [left, right] = samples;
    if (left.length !== right.length) {
      throw new Error(`Stereo channels length mismatch: ${left.length} vs ${right.length}`);
    }
  } else {
    left = samples;
    right = samples;
  }

  const frameCount = left.length;
  const bitsPerSample = format === "f32" ? 32 : 16;
  const blockAlign = channels * (bitsPerSample / 8);
  const byteRate = sampleRate * blockAlign;
  const dataByteSize = frameCount * blockAlign;

  const buffer = Buffer.alloc(RIFF_HEADER_BYTES + dataByteSize);
  buffer.write("RIFF", 0, "latin1");
  buffer.writeUInt32LE(36 + dataByteSize, 4);
  buffer.write("WAVE", 8, "latin1");
  buffer.write("fmt ", 12, "latin1");
  buffer.writeUInt32LE(16, 16);
  buffer.writeUInt16LE(format === "f32" ? 3 : 1, 20);
  buffer.writeUInt16LE(channels, 22);
  buffer.writeUInt32LE(sampleRate, 24);
  buffer.writeUInt32LE(byteRate, 28);
  buffer.writeUInt16LE(blockAlign, 32);
  buffer.writeUInt16LE(bitsPerSample, 34);
  buffer.write("data", 36, "latin1");
  buffer.writeUInt32LE(dataByteSize, 40);

  let offset = RIFF_HEADER_BYTES;
  for (let i = 0; i < frameCount; i += 1) {
    const lSample = clampSample(left[i] ?? 0);
    if (format === "f32") {
      buffer.writeFloatLE(lSample, offset);
      offset += 4;
      if (channels === 2 && right) {
        buffer.writeFloatLE(clampSample(right[i] ?? 0), offset);
        offset += 4;
      }
    } else {
      buffer.writeInt16LE(Math.round(lSample * 32_767), offset);
      offset += 2;
      if (channels === 2 && right) {
        buffer.writeInt16LE(Math.round(clampSample(right[i] ?? 0) * 32_767), offset);
        offset += 2;
      }
    }
  }
  return buffer;
}

export function parseWavToMono16k(wav: Buffer): ParsedWavResult {
  if (wav.length < RIFF_HEADER_BYTES) {
    throw new Error(`WAV buffer too short: ${wav.length} bytes`);
  }
  if (wav.toString("latin1", 0, 4) !== "RIFF" || wav.toString("latin1", 8, 12) !== "WAVE") {
    throw new Error("Buffer is not a RIFF/WAVE container");
  }

  let formatTag = 0;
  let channels = 0;
  let sampleRate = 0;
  let bitsPerSample = 0;
  let dataStart = -1;
  let dataSize = 0;

  let at = 12;
  while (at + 8 <= wav.length) {
    const chunkId = wav.toString("latin1", at, at + 4);
    const chunkSize = wav.readUInt32LE(at + 4);
    const content = at + 8;
    if (content + chunkSize > wav.length) {
      throw new Error(`WAV chunk '${chunkId}' overflows buffer`);
    }
    if (chunkId === "fmt ") {
      if (chunkSize < 16) throw new Error(`WAV fmt chunk too short: ${chunkSize}`);
      formatTag = wav.readUInt16LE(content);
      channels = wav.readUInt16LE(content + 2);
      sampleRate = wav.readUInt32LE(content + 4);
      bitsPerSample = wav.readUInt16LE(content + 14);
    } else if (chunkId === "data") {
      dataStart = content;
      dataSize = chunkSize;
    }
    at = content + chunkSize + (chunkSize % 2);
  }

  if (dataStart < 0) throw new Error("WAV buffer is missing a data chunk");
  if (channels !== 1 && channels !== 2)
    throw new Error(`Unsupported WAV channel count: ${channels}`);
  if (!((formatTag === 3 && bitsPerSample === 32) || (formatTag === 1 && bitsPerSample === 16))) {
    throw new Error(`Unsupported WAV formatTag=${formatTag} bits=${bitsPerSample}`);
  }

  const format: WavSampleFormat = formatTag === 3 ? "f32" : "i16";
  const blockAlign = channels * (bitsPerSample / 8);
  if (dataSize % blockAlign !== 0) {
    throw new Error(`WAV data size ${dataSize} is not aligned to blockAlign ${blockAlign}`);
  }

  const frameCount = dataSize / blockAlign;
  const rawMono = new Float32Array(frameCount);
  let pos = dataStart;

  for (let i = 0; i < frameCount; i += 1) {
    if (format === "f32") {
      const left = wav.readFloatLE(pos);
      pos += 4;
      rawMono[i] = channels === 2 ? 0.5 * (left + wav.readFloatLE(pos)) : left;
      if (channels === 2) pos += 4;
    } else {
      const left = wav.readInt16LE(pos) / 32_768;
      pos += 2;
      rawMono[i] = channels === 2 ? 0.5 * (left + wav.readInt16LE(pos) / 32_768) : left;
      if (channels === 2) pos += 2;
    }
  }

  const mono16k = resampleLinear(rawMono, sampleRate, WHISPER_SAMPLE_RATE);
  return {
    sampleRate,
    channels,
    format,
    bitsPerSample: bitsPerSample as 16 | 32,
    frameCount,
    rawMono,
    mono16k,
    rms: computeRms(mono16k),
  };
}

export function buildWavPreset(presetId: WavPresetId, options: { overCap?: boolean } = {}): Buffer {
  const tone = (sampleRate: number, amplitude: number, frameCount: number) =>
    generateSineWave({ sampleRate, frequencyHz: 440, amplitude, frameCount });

  switch (presetId) {
    case "speech_tone_48k_stereo": {
      const samples = tone(48_000, 0.25, 48_000);
      return buildWavBuffer({
        sampleRate: 48_000,
        channels: 2,
        format: "f32",
        samples: [samples, samples],
      });
    }
    case "speech_tone_16k_mono":
      return buildWavBuffer({
        sampleRate: WHISPER_SAMPLE_RATE,
        channels: 1,
        format: "f32",
        samples: tone(WHISPER_SAMPLE_RATE, 0.25, WHISPER_SAMPLE_RATE),
      });
    case "silence_sub_threshold":
      return buildWavBuffer({
        sampleRate: 48_000,
        channels: 1,
        format: "f32",
        samples: tone(48_000, 0.005, 48_000),
      });
    case "silence_above_threshold":
      return buildWavBuffer({
        sampleRate: 48_000,
        channels: 1,
        format: "f32",
        samples: tone(48_000, 0.012, 48_000),
      });
    case "short_hold_250ms":
      return buildWavBuffer({
        sampleRate: WHISPER_SAMPLE_RATE,
        channels: 1,
        format: "f32",
        samples: tone(WHISPER_SAMPLE_RATE, 0.25, 4_000),
      });
    case "long_clip_120s_boundary":
      return buildWavBuffer({
        sampleRate: WHISPER_SAMPLE_RATE,
        channels: 1,
        format: "f32",
        samples: tone(
          WHISPER_SAMPLE_RATE,
          0.2,
          options.overCap ? VOICE_OVER_CAP_FRAMES : VOICE_MAX_CAPTURE_SAMPLES,
        ),
      });
    case "asymmetric_stereo_48k": {
      const frameCount = Math.round(48_000 * 0.6);
      return buildWavBuffer({
        sampleRate: 48_000,
        channels: 2,
        format: "i16",
        samples: [tone(48_000, 0.3, frameCount), new Float32Array(frameCount)],
      });
    }
  }
}

export function writeWavFixturePreset(
  dir: string,
  presetId: WavPresetId,
  options: { overCap?: boolean } = {},
): string {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const filePath = join(dir, WAV_PRESET_SPECS[presetId].filename);
  writeFileSync(filePath, buildWavPreset(presetId, options), { mode: 0o600 });
  return filePath;
}

export function validateVoiceClip(
  samples: Float32Array,
): ReturnType<typeof voiceClipSchema.safeParse> {
  return voiceClipSchema.safeParse(samples);
}
