#version 460 core
#include <flutter/runtime_effect.glsl>

// Single-pass scalar-domain thermal upscaling and sharpening shader.
//
// Strictly conforms to Flutter's GLSL subset: texture(sampler2D, vec2) only
// (no texelFetch), exact texel-centre sampling for 16-bit R+G unpacking,
// full 0/90/180/270 rotation & mirror, and Impeller/GLES Y-flip handling.

uniform vec2 uOutputSize;     // 0, 1
uniform vec2 uTexSize;        // 2, 3
uniform float uQuarterTurns;  // 4: 0, 1, 2, 3 (clockwise)
uniform float uMirror;        // 5: 0 or 1 (horizontal mirror after rotation)
uniform float uStrength;      // 6: RCAS sharpening strength 0.0 .. 1.0
uniform float uOpacity;       // 7: output opacity 0.0 .. 1.0
uniform vec4 uCrop;          // 8..11: left, top, width, height
uniform float uOvershoot;     // 12: allowed fraction beyond local extrema
uniform sampler2D uScalar;    // 0: RGBA8888 (R=hi8, G=lo8, B=valid)
uniform sampler2D uPalette;   // 1: 256x1 RGBA8888 LUT

out vec4 fragColor;

vec2 displayToSensorUV(vec2 disp, float turns, float mirror) {
  float a = mirror > 0.5 ? (1.0 - disp.x) : disp.x;
  float b = disp.y;
  if (turns < 0.5) {
    return vec2(a, b);
  } else if (turns < 1.5) {
    return vec2(b, 1.0 - a);
  } else if (turns < 2.5) {
    return vec2(1.0 - a, 1.0 - b);
  } else {
    return vec2(1.0 - b, a);
  }
}

vec4 sampleRawTexel(vec2 idx) {
  vec2 clamped = clamp(idx, vec2(0.0), uTexSize - vec2(1.0));
  vec2 uv = (clamped + vec2(0.5)) / uTexSize;
#if defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)
  // Flutter <= 3.44 Impeller OpenGL ES required manual Y flip on sampled textures.
  // Flutter >= 3.45 removed the flip and defines IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED.
  uv.y = 1.0 - uv.y;
#endif
  return texture(uScalar, uv);
}

float decodeScalar16(vec4 c) {
  // Exact inverse of packScalar16: q = hi*256 + lo, q/65535 = (r*256 + g)/257.
  return (c.r * 256.0 + c.g) / 257.0;
}

float decodeOrFill(float fallback, vec4 tap) {
  return tap.b >= 0.5 ? decodeScalar16(tap) : fallback;
}

vec4 catmullRomWeights(float t) {
  float t2 = t * t;
  float t3 = t2 * t;
  return vec4(
    -0.5 * t + t2 - 0.5 * t3,
    1.0 - 2.5 * t2 + 1.5 * t3,
    0.5 * t + 2.0 * t2 - 1.5 * t3,
    -0.5 * t2 + 0.5 * t3
  );
}

float bilerp2x2(float v00, float v10, float v01, float v11, vec2 f) {
  float top = mix(v00, v10, f.x);
  float bot = mix(v01, v11, f.x);
  return mix(top, bot, f.y);
}

void main() {
  vec2 dispUV = clamp(FlutterFragCoord().xy / max(uOutputSize, vec2(1.0)), 0.0, 1.0);
  vec2 sensorUV = displayToSensorUV(dispUV, uQuarterTurns, uMirror);

  // Continuous texel coordinate where texel centres lie at integers.
  sensorUV = uCrop.xy + sensorUV * uCrop.zw;
  vec2 pos = sensorUV * uTexSize - vec2(0.5);
  vec2 base = floor(pos);
  vec2 f = clamp(pos - base, 0.0, 1.0);

  // Inner 2x2 quad.
  vec4 t11 = sampleRawTexel(base + vec2(0.0, 0.0));
  vec4 t21 = sampleRawTexel(base + vec2(1.0, 0.0));
  vec4 t12 = sampleRawTexel(base + vec2(0.0, 1.0));
  vec4 t22 = sampleRawTexel(base + vec2(1.0, 1.0));

  // Track whether the nearest sensor pixel is valid (non-NaN in temperature model).
  vec4 nearestTexel = f.y < 0.5 ? (f.x < 0.5 ? t11 : t21) : (f.x < 0.5 ? t12 : t22);
  bool validPixel = nearestTexel.b >= 0.5;

  // Extend the nearest valid centre into missing taps, including the
  // outer cubic ring. The original nearest validity still masks output.
  float fallback = decodeScalar16(nearestTexel);
  float s11 = decodeOrFill(fallback, t11);
  float s21 = decodeOrFill(fallback, t21);
  float s12 = decodeOrFill(fallback, t12);
  float s22 = decodeOrFill(fallback, t22);

  // Remaining 8 taps of the 12-tap diamond/cross footprint (also used by RCAS).
  float s10 = decodeOrFill(fallback, sampleRawTexel(base + vec2( 0.0, -1.0)));
  float s20 = decodeOrFill(fallback, sampleRawTexel(base + vec2( 1.0, -1.0)));
  float s01 = decodeOrFill(fallback, sampleRawTexel(base + vec2(-1.0,  0.0)));
  float s31 = decodeOrFill(fallback, sampleRawTexel(base + vec2( 2.0,  0.0)));
  float s02 = decodeOrFill(fallback, sampleRawTexel(base + vec2(-1.0,  1.0)));
  float s32 = decodeOrFill(fallback, sampleRawTexel(base + vec2( 2.0,  1.0)));
  float s13 = decodeOrFill(fallback, sampleRawTexel(base + vec2( 0.0,  2.0)));
  float s23 = decodeOrFill(fallback, sampleRawTexel(base + vec2( 1.0,  2.0)));

  float min4 = min(min(s11, s21), min(s12, s22));
  float max4 = max(max(s11, s21), max(s12, s22));
  float s00 = decodeOrFill(fallback, sampleRawTexel(base + vec2(-1.0, -1.0)));
  float s30 = decodeOrFill(fallback, sampleRawTexel(base + vec2( 2.0, -1.0)));
  float s03 = decodeOrFill(fallback, sampleRawTexel(base + vec2(-1.0,  2.0)));
  float s33 = decodeOrFill(fallback, sampleRawTexel(base + vec2( 2.0,  2.0)));
  vec4 wx = catmullRomWeights(f.x);
  vec4 wy = catmullRomWeights(f.y);
  float row0 = wx.x * s00 + wx.y * s10 + wx.z * s20 + wx.w * s30;
  float row1 = wx.x * s01 + wx.y * s11 + wx.z * s21 + wx.w * s31;
  float row2 = wx.x * s02 + wx.y * s12 + wx.z * s22 + wx.w * s32;
  float row3 = wx.x * s03 + wx.y * s13 + wx.z * s23 + wx.w * s33;
  float crVal = wy.x * row0 + wy.y * row1 + wy.z * row2 + wy.w * row3;
  float upVal = clamp(crVal, min4, max4);

  // Single-pass scalar RCAS sharpening reusing the 12-tap grid (C0-continuous).
  float finalVal = upVal;
  float strength = clamp(uStrength, 0.0, 1.0);
  if (strength > 0.001) {
    float nVal = bilerp2x2(s10, s20, s11, s21, f);
    float sVal = bilerp2x2(s12, s22, s13, s23, f);
    float wVal = bilerp2x2(s01, s11, s02, s12, f);
    float eVal = bilerp2x2(s21, s31, s22, s32, f);

    float mn4 = min(min(nVal, sVal), min(wVal, eVal));
    float mx4 = max(max(nVal, sVal), max(wVal, eVal));
    float mn5 = min(mn4, upVal);
    float mx5 = max(mx4, upVal);

    float range = mx5 - mn5;
    // Attenuate sharpening on flat low-contrast sensor noise (NETD floor).
    float contrastGate = smoothstep(0.008, 0.035, range);
    // AMD RCAS local noise suppression (nz): penalises isolated single-pixel spikes.
    float nz = 0.25 * (nVal + sVal + wVal + eVal) - upVal;
    float noiseGate = 1.0 - 0.5 * clamp(abs(nz) / max(range, 1e-5), 0.0, 1.0);

    // Safe negative lobe bound (FSR_RCAS_LIMIT = 0.25 - 1/16 = 0.1875).
    float hitMin = mn5 / max(4.0 * mx4, 1e-5);
    float hitMax = (1.0 - mx5) / max(4.0 * (1.0 - mn4), 1e-5);
    float maxLobe = min(min(hitMin, hitMax), 0.1875);
    float lobe = -maxLobe * strength * noiseGate * contrastGate;

    float sharp = (lobe * (nVal + sVal + wVal + eVal) + upVal) / (4.0 * lobe + 1.0);
    // Guard against overshoot halos while retaining crisp silhouette contrast.
    float loBound = max(0.0, mn5 - uOvershoot * range);
    float hiBound = min(1.0, mx5 + uOvershoot * range);
    finalVal = clamp(sharp, loBound, hiBound);
  }

  // Palette lookup at exact texel centres [0.5/256, 255.5/256].
  float lutU = (clamp(finalVal, 0.0, 1.0) * 255.0 + 0.5) / 256.0;
  vec4 pal = texture(uPalette, vec2(lutU, 0.5));
  vec3 rgb = validPixel ? pal.rgb : vec3(0.0);
  fragColor = vec4(rgb * uOpacity, uOpacity);
}
