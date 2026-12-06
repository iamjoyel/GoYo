#version 460 core

#include <flutter/runtime_effect.glsl>

precision highp float;

// The uniform order is the contract with the painter in
// lib/widgets/globe_view.dart: setFloat indices are noted beside each.
uniform vec2 uCenter;   // 0-1   disc centre, logical px
uniform float uRadius;  // 2     disc radius, logical px
uniform float uAlpha;   // 3     layer opacity; the output is premultiplied
// view -> world, as its three columns. Not a mat3: Impeller's GLES backend
// cannot bind a 36-byte uniform and aborts the whole app on the first draw.
uniform vec3 uRotX;     // 4-6   column 0
uniform vec3 uRotY;     // 7-9   column 1
uniform vec3 uRotZ;     // 10-12 column 2
uniform vec3 uBackdrop; // 13-15 space
uniform vec3 uRim;      // 16-18 atmosphere tint
uniform sampler2D uTexture;

out vec4 fragColor;

const float PI = 3.14159265358979;

void main() {
  vec2 p = (FlutterFragCoord().xy - uCenter) / uRadius;
  float d = length(p);
  float aa = 1.5 / uRadius;
  float inside = 1.0 - smoothstep(1.0 - aa, 1.0 + aa, d);

  float glow = exp(-max(d - 1.0, 0.0) * 9.0) * 0.55;
  vec3 space = uBackdrop + uRim * glow;

  vec3 globe = space;
  if (d < 1.0 + aa) {
    float z = sqrt(max(1.0 - d * d, 0.0));
    vec3 n = vec3(p.x, -p.y, z);
    vec3 w = mat3(uRotX, uRotY, uRotZ) * n;
    float lat = asin(clamp(w.y, -1.0, 1.0));
    float lon = atan(w.x, w.z);
    vec2 uv = vec2(lon / (2.0 * PI) + 0.5, 0.5 - lat / PI);
    vec3 tex = texture(uTexture, uv).rgb;
    vec3 light = normalize(vec3(-0.35, 0.45, 0.82));
    float diffuse = 0.62 + 0.38 * max(dot(n, light), 0.0);
    float limb = mix(1.0, 0.55, (1.0 - z) * (1.0 - z));
    float rim = pow(1.0 - z, 3.0) * 0.55;
    globe = mix(tex * diffuse * limb, uRim, rim);
  }
  vec3 color = mix(space, globe, inside);
  fragColor = vec4(color * uAlpha, uAlpha);
}
