#version 460 core
#include <flutter/runtime_effect.glsl>

// Single-pass scalar-domain thermal upscaling and sharpening shader.
//
// Modes (uMode):
//   1.0 (V1): Clamped Catmull-Rom 4x4 bicubic + 5-tap scalar RCAS.
//   2.0 (V2): Edge-directed 12-tap scalar SGSR 1.0 (structure-tensor
//             anisotropic fast-Lanczos2, flat-region edgeThreshold skip,
//             strict min4/max4 anti-ringing clamp) + 5-tap scalar RCAS.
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
uniform float uMode;          // 8: 1.0 = V1 (Catmull-Rom), 2.0 = V2 (SGSR 12-tap)

uniform vec4 uCrop;          // 9..12: left, top, width, height
uniform sampler2D uScalar;    // 0: 256x192 RGBA8888 (R=hi8, G=lo8, B=valid)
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

// Qualcomm SGSR 1.0 / FSR EASU fast Lanczos2 radial kernel for squared radius x2.
// Zero at x2 = 1 and x2 >= 4, gentle negative lobe on (1, 4) for crisp edges.
float fastLanczos2(float x2) {
  float clamped = min(x2, 4.0);
  float wa = 0.4 * clamped - 1.0;
  float wb = 0.25 * clamped - 1.0;
  return (1.5625 * wa * wa - 0.5625) * (wb * wb);
}

float sgsrTapWeight(
  vec2 offset,
  vec2 f,
  vec2 tangent,
  vec2 normal,
  float scaleT,
  float scaleN
) {
  vec2 d = offset - f;
  float ut = dot(d, tangent) * scaleT;
  float un = dot(d, normal) * scaleN;
  return fastLanczos2(ut * ut + un * un);
}

void main() {
  vec2 dispUV = clamp(FlutterFragCoord().xy / max(uOutputSize, vec2(1.0)), 0.0, 1.0);
  vec2 sensorUV = displayToSensorUV(dispUV, uQuarterTurns, uMirror);

  // Continuous texel coordinate where texel centres lie at integers.
  sensorUV = uCrop.xy + sensorUV * uCrop.zw;
  vec2 pos = sensorUV * uTexSize - vec2(0.5);
  vec2 base = floor(pos);
  vec2 f = clamp(pos - base, 0.0, 1.0);

  // Inner 2x2 quad (shared by V1 and V2).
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
  float upVal;

  if (uMode >= 1.5) {
    // --- V2: Single-pass 12-tap scalar SGSR 1.0 (edge-directed Lanczos2) ---
    float bilerpVal = bilerp2x2(s11, s21, s12, s22, f);

    float min12 = min(min4, min(min(min(s10, s20), min(s01, s31)), min(min(s02, s32), min(s13, s23))));
    float max12 = max(max4, max(max(max(s10, s20), max(s01, s31)), max(max(s02, s32), max(s13, s23))));
    float span12 = max12 - min12;

    // Flat-region edgeThreshold early-out to avoid sharpening NETD sensor noise.
    const float edgeThreshold = 0.008;
    if (span12 <= edgeThreshold) {
      upVal = bilerpVal;
    } else {
      // Bilinearly weighted 2x2 structure tensor over the 4 inner corners.
      // Using outer products (g * g^T) avoids gradient cancellation on 1-px twigs.
      float dx11 = s21 - s01;
      float dy11 = s12 - s10;
      float dx21 = s31 - s11;
      float dy21 = s22 - s20;
      float dx12 = s22 - s02;
      float dy12 = s13 - s11;
      float dx22 = s32 - s12;
      float dy22 = s23 - s21;

      float w11 = (1.0 - f.x) * (1.0 - f.y);
      float w21 = f.x * (1.0 - f.y);
      float w12 = (1.0 - f.x) * f.y;
      float w22 = f.x * f.y;

      float jxx = w11 * dx11 * dx11 + w21 * dx21 * dx21 + w12 * dx12 * dx12 + w22 * dx22 * dx22;
      float jyy = w11 * dy11 * dy11 + w21 * dy21 * dy21 + w12 * dy12 * dy12 + w22 * dy22 * dy22;
      float jxy = w11 * dx11 * dy11 + w21 * dx21 * dy21 + w12 * dx12 * dy12 + w22 * dx22 * dy22;

      float trace = jxx + jyy;
      float diff = jxx - jyy;
      float disc = sqrt(max(diff * diff + 4.0 * jxy * jxy, 0.0));

      // Principal eigenvector = edge normal (across edge); tangent = along edge.
      vec2 normal = diff >= 0.0
          ? vec2(diff + disc, 2.0 * jxy)
          : vec2(2.0 * jxy, -diff + disc);
      float nLen2 = dot(normal, normal);
      normal = nLen2 > 1e-12 ? normal * inversesqrt(nLen2) : vec2(1.0, 0.0);
      vec2 tangent = vec2(-normal.y, normal.x);

      // Edge coherence [0..1] gated by local thermal contrast above NETD.
      float coherence = disc / max(trace, 1e-6);
      float edgeGate = smoothstep(edgeThreshold, 0.024, span12);
      float aniso = clamp(coherence * edgeGate, 0.0, 1.0);

      // Elongate kernel along the edge (bridges diagonal jaggies) and tighten
      // across the edge (sharper, cleaner silhouette transition).
      float scaleT = mix(1.0, 0.60, aniso);
      float scaleN = mix(1.0, 1.50, aniso);

      float wt;
      float accVal = 0.0;
      float accW = 0.0;

      wt = sgsrTapWeight(vec2( 0.0, -1.0), f, tangent, normal, scaleT, scaleN); accVal += wt * s10; accW += wt;
      wt = sgsrTapWeight(vec2( 1.0, -1.0), f, tangent, normal, scaleT, scaleN); accVal += wt * s20; accW += wt;
      wt = sgsrTapWeight(vec2(-1.0,  0.0), f, tangent, normal, scaleT, scaleN); accVal += wt * s01; accW += wt;
      wt = sgsrTapWeight(vec2( 0.0,  0.0), f, tangent, normal, scaleT, scaleN); accVal += wt * s11; accW += wt;
      wt = sgsrTapWeight(vec2( 1.0,  0.0), f, tangent, normal, scaleT, scaleN); accVal += wt * s21; accW += wt;
      wt = sgsrTapWeight(vec2( 2.0,  0.0), f, tangent, normal, scaleT, scaleN); accVal += wt * s31; accW += wt;
      wt = sgsrTapWeight(vec2(-1.0,  1.0), f, tangent, normal, scaleT, scaleN); accVal += wt * s02; accW += wt;
      wt = sgsrTapWeight(vec2( 0.0,  1.0), f, tangent, normal, scaleT, scaleN); accVal += wt * s12; accW += wt;
      wt = sgsrTapWeight(vec2( 1.0,  1.0), f, tangent, normal, scaleT, scaleN); accVal += wt * s22; accW += wt;
      wt = sgsrTapWeight(vec2( 2.0,  1.0), f, tangent, normal, scaleT, scaleN); accVal += wt * s32; accW += wt;
      wt = sgsrTapWeight(vec2( 0.0,  2.0), f, tangent, normal, scaleT, scaleN); accVal += wt * s13; accW += wt;
      wt = sgsrTapWeight(vec2( 1.0,  2.0), f, tangent, normal, scaleT, scaleN); accVal += wt * s23; accW += wt;

      float sgsrVal = abs(accW) > 1e-5 ? (accVal / accW) : bilerpVal;
      // Strict min4/max4 anti-ringing clamp prevents dark/bright halos.
      float clampedSgsr = clamp(sgsrVal, min4, max4);
      upVal = mix(bilerpVal, clampedSgsr, edgeGate);
    }
  } else {
    // --- V1: Clamped Catmull-Rom 4x4 bicubic interpolation ---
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
    upVal = clamp(crVal, min4, max4);
  }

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
    float loBound = max(0.0, mn5 - 0.12 * range);
    float hiBound = min(1.0, mx5 + 0.12 * range);
    finalVal = clamp(sharp, loBound, hiBound);
  }

  // Palette lookup at exact texel centres [0.5/256, 255.5/256].
  float lutU = (clamp(finalVal, 0.0, 1.0) * 255.0 + 0.5) / 256.0;
  vec4 pal = texture(uPalette, vec2(lutU, 0.5));
  vec3 rgb = validPixel ? pal.rgb : vec3(0.0);
  fragColor = vec4(rgb * uOpacity, uOpacity);
}
