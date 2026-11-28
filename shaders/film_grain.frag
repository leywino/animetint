// Procedural film grain, evaluated per pixel on the GPU.
//
// Replaces the CPU-generated 256x256 noise tile and the 42 ms jitter timer:
// the field is never rasterized ahead of use, and the animation is driven by
// a single `time` uniform.
//
// The shader emits a full-strength noise field only. Grain strength is applied
// by the painter as an alpha-scaling ColorFilter, because the CPU fallback
// scales strength through its tile's alpha instead and both paths must stay in
// step.

#version 320 es

precision highp float;
precision highp int;

#include <flutter/runtime_effect.glsl>

// Grain cell edge in device pixels.
uniform float uCellSize;
// 0..1 strength; scales the noise magnitude the way the old paint alpha did.
uniform float uStrength;
// Seconds since the animation started, already quantized to the film cadence.
uniform float uTime;

out vec4 fragColor;

float hash(vec2 p) {
  return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

void main() {
  vec2 coord = FlutterFragCoord().xy;

  // Cell coordinates, offset by a per-frame jitter so the grain shuffles
  // across the screen instead of merely re-shading in place.
  vec2 cell = floor(coord / max(uCellSize, 0.001));

  // The time uniform is already stepped at film rate, but floor it again so a
  // device compositing above 24 fps cannot drift the seed mid-frame.
  float step = floor(uTime * 24.0);
  vec2 seed = vec2(hash(vec2(step, 17.0)), hash(vec2(step, 91.0))) * 1024.0;

  // Two hashes summed and centered give a triangular distribution: dense near
  // zero with no hard clipping, which reads as film rather than TV static.
  float a = hash(cell + seed);
  float b = hash(cell + seed + vec2(37.0, 71.0));
  float n = a + b - 1.0;

  float alpha = abs(n) * uStrength;

  // Skia expects premultiplied output from a runtime effect: bright speckles
  // carry luminance, dark ones carry alpha only.
  fragColor = n > 0.0 ? vec4(alpha, alpha, alpha, alpha)
                      : vec4(0.0, 0.0, 0.0, alpha);
}