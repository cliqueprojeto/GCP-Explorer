import Foundation

// Núcleo de imagem em Metal, compilado em tempo de execução (o app é montado só com swiftc, sem .metallib).
// Texturas de trabalho: RGB com gama, alfa direto (não pré-multiplicado).

enum DevelopShaders {
    /// Uniformes por nome: a mesma lista gera os #define do Metal e a ordem dos valores no Swift.
    static let warpNames = ["m0", "m1", "m2", "m3", "m4", "m5", "m6", "m7", "m8", "lensOn", "lkind", "la", "lb", "lc", "sH", "sV", "sL", "man", "tkind",
                            "tr0", "tr1", "tr2", "tr3", "tb0", "tb1", "tb2", "tb3", "sT", "v1", "v2", "v3", "mv", "mvp", "zoom", "ax", "ay", "sw", "sh"]
    static let toneNames = ["ex", "br", "ct", "wh", "bl", "fade", "clar", "tex", "hl", "shd", "temp", "tint", "hueC", "hueS", "sat", "vib", "hueOn",
                            "nmask", "hslOn", "bwOn", "pcOn", "cvOn", "gradeOn", "blend", "pivot", "filmK", "matOn", "fbwOn", "fcOn", "inv",
                            "splitA", "s0r", "s0g", "s0b", "s1r", "s1g", "s1b", "mono", "sepia", "localClar"]
    static let finishNames = ["vig", "style", "shape", "start", "span", "pw", "axx", "ayy", "cx", "cy", "sx", "sy", "ca", "sa", "norm", "invert", "high",
                              "cr", "cg", "cb", "paint", "grain", "cell", "rough", "scale"]

    static func defines(_ prefix: String, _ names: [String]) -> String {
        names.enumerated().map { "#define \(prefix)_\($1) \(prefix)[\($0)]" }.joined(separator: "\n")
    }
    static var source: String {
        ["#include <metal_stdlib>\nusing namespace metal;", defines("G", warpNames), defines("T", toneNames), defines("F", finishNames), common, warp, blur, tone, detail, finish, comic].joined(separator: "\n")
    }

    private static let common = """
    constexpr sampler lin(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler near(coord::normalized, address::clamp_to_edge, filter::nearest);
    typedef texture2d<float, access::read> RT;
    typedef texture2d<float, access::sample> ST;
    typedef texture2d<float, access::write> WT;
    inline float luma(float3 c) { return dot(c, float3(0.299, 0.587, 0.114)); }
    inline float sm(float t) { t = saturate(t); return t * t * (3.0 - 2.0 * t); }
    inline float lutAt(constant float *L, int k, float v) {
        float x = saturate(v) * 255.0; int i = int(x); float f = x - float(i);
        constant float *q = L + k * 256;
        return i >= 255 ? q[255] : mix(q[i], q[i + 1], f);
    }
    inline float lensK(float rn, constant float *G) {
        float k = 1.0 + G_man * rn * rn; int kind = int(G_lkind);
        if (kind == 1) { float r = rn * G_sH; k *= G_la * r * r * r + G_lb * r * r + G_lc * r + 1.0 - G_la - G_lb - G_lc; }
        else if (kind == 2) { float r = rn * G_sH; k *= 1.0 - G_la + G_la * r * r; }
        else if (kind == 3) { float r2 = rn * rn * G_sH * G_sH; k *= 1.0 + G_la * r2 + G_lb * r2 * r2; }
        else if (kind == 4) { float r2 = rn * rn * G_sL * G_sL; k *= 1.0 + G_la * r2 + G_lb * r2 * r2 + G_lc * r2 * r2 * r2; }
        return k;
    }
    // ponto do resultado (0-1) -> ponto na foto (0-1); z <= 0 = fora
    inline float3 toSource(float2 uv, constant float *G) {
        float w = G_m6 * uv.x + G_m7 * uv.y + G_m8;
        if (w <= 1e-6) return float3(0, 0, -1);
        float2 s = float2(G_m0 * uv.x + G_m1 * uv.y + G_m2, G_m3 * uv.x + G_m4 * uv.y + G_m5) / w;
        if (G_lensOn > 0.5) { float2 d = (s - 0.5) * G_zoom; s = 0.5 + d * lensK(length(d * float2(G_ax, G_ay)), G); }
        return float3(s, 1);
    }
    """

    private static let warp = """
    inline float4 cubic(ST t, float2 uv) {
        float2 size = float2(t.get_width(), t.get_height());
        float2 p = uv * size, c = floor(p - 0.5) + 0.5, f = p - c;
        float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f)), w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
        float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f)), w3 = f * f * (-0.5 + 0.5 * f);
        float2 w12 = w1 + w2;
        float2 a = (c - 1.0) / size, b = (c + w2 / w12) / size, d = (c + 2.0) / size;
        float4 r = t.sample(lin, float2(a.x, a.y)) * w0.x * w0.y + t.sample(lin, float2(b.x, a.y)) * w12.x * w0.y + t.sample(lin, float2(d.x, a.y)) * w3.x * w0.y;
        r += t.sample(lin, float2(a.x, b.y)) * w0.x * w12.y + t.sample(lin, b) * w12.x * w12.y + t.sample(lin, float2(d.x, b.y)) * w3.x * w12.y;
        r += t.sample(lin, float2(a.x, d.y)) * w0.x * w3.y + t.sample(lin, float2(b.x, d.y)) * w12.x * w3.y + t.sample(lin, d) * w3.x * w3.y;
        return max(r, 0.0);
    }
    inline float4 straight(float4 c) { return c.a > 0.0001 ? float4(c.rgb / c.a, min(c.a, 1.0)) : float4(0); }
    inline float tca(float r, float a, float b, float c, float d, int kind) {
        if (kind == 2) { float q = r * r; return a + b * q + c * q * q + d * q * q * q; }
        return a + b * r + c * r * r;
    }
    kernel void warp(ST src [[texture(0)]], WT dst [[texture(1)]], constant float *G [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float2 size = float2(dst.get_width(), dst.get_height());
        float3 s = toSource((float2(gid) + 0.5) / size, G);
        if (s.z < 0.0) { dst.write(float4(0), gid); return; }
        float2 q = s.xy * float2(G_sw, G_sh);
        float edge = min(min(q.x, q.y), min(G_sw - q.x, G_sh - q.y));
        float cover = saturate(edge + 1.0);
        if (cover <= 0.0) { dst.write(float4(0), gid); return; }
        float4 c = straight(cubic(src, s.xy));
        if (G_lensOn > 0.5) {
            float2 d = s.xy - 0.5; float rn = length(d * float2(G_ax, G_ay));
            int tk = int(G_tkind);
            if (tk > 0) {
                float r = rn * G_sT;
                c.r = straight(cubic(src, 0.5 + d * tca(r, G_tr0, G_tr1, G_tr2, G_tr3, tk))).r;
                c.b = straight(cubic(src, 0.5 + d * tca(r, G_tb0, G_tb1, G_tb2, G_tb3, tk))).b;
            }
            float g = 1.0;
            if (G_v1 != 0.0 || G_v2 != 0.0 || G_v3 != 0.0) { float r2 = rn * rn * G_sV * G_sV; g = 1.0 / max(0.2, 1.0 + G_v1 * r2 + G_v2 * r2 * r2 + G_v3 * r2 * r2 * r2); }
            if (G_mv != 0.0) g *= 1.0 + G_mv * 0.9 * pow(rn, G_mvp);
            if (g != 1.0) c.rgb *= pow(max(g, 0.0), 0.4545);
        }
        dst.write(float4(min(c.rgb, 1.0), c.a * cover), gid);
    }
    kernel void defringe(RT src [[texture(0)]], WT dst [[texture(1)]], constant float *P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 c = src.read(gid);
        float mx = max3(c.r, c.g, c.b), mn = min3(c.r, c.g, c.b), d = mx - mn;
        if (d < 18.0 / 255.0) { dst.write(c, gid); return; }
        float h = mx == c.r ? (c.g - c.b) / d * 60.0 : mx == c.g ? (2.0 + (c.b - c.r) / d) * 60.0 : (4.0 + (c.r - c.g) / d) * 60.0;
        if (h < 0.0) h += 360.0;
        float w = max(saturate(1.0 - abs(h - 290.0) / 45.0) * P[0], saturate(1.0 - abs(h - 115.0) / 45.0) * P[1]);
        if (w <= 0.0) { dst.write(c, gid); return; }
        int2 m = int2(src.get_width(), src.get_height()) - 1; int R = max(1, int(round(float(min(m.x, m.y)) / 900.0)));
        float l = luma(c.rgb), e = 0.0;
        for (int k = -2; k <= 2; k++) {
            int2 a = clamp(int2(gid) + int2(k * R, 0), int2(0), m), b = clamp(int2(gid) + int2(0, k * R), int2(0), m);
            e = max3(e, abs(luma(src.read(uint2(a)).rgb) - l), abs(luma(src.read(uint2(b)).rgb) - l));
        }
        e = saturate((e - 25.0 / 255.0) * 255.0 / 60.0) * w;
        dst.write(float4(mix(c.rgb, float3(l), e), c.a), gid);
    }
    """

    private static let blur = """
    kernel void lumaPass(RT src [[texture(0)]], WT dst [[texture(1)]], uint2 gid [[thread_position_in_grid]]) { dst.write(float4(luma(src.read(gid).rgb)), gid); }
    kernel void darkPass(RT src [[texture(0)]], WT dst [[texture(1)]], uint2 gid [[thread_position_in_grid]]) { float4 c = src.read(gid); dst.write(float4(min3(c.r, c.g, c.b)), gid); }
    // caixa separável com raio fracionário: B = (dx, dy, raio)
    kernel void box(RT src [[texture(0)]], WT dst [[texture(1)]], constant float *B [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int2 m = int2(src.get_width(), src.get_height()) - 1, d = int2(int(B[0]), int(B[1])), p = int2(gid);
        int r = int(B[2]); float f = B[2] - float(r);
        float4 a = src.read(gid);
        for (int i = 1; i <= r; i++) a += src.read(uint2(clamp(p + d * i, int2(0), m))) + src.read(uint2(clamp(p - d * i, int2(0), m)));
        if (f > 0.0) a += f * (src.read(uint2(clamp(p + d * (r + 1), int2(0), m))) + src.read(uint2(clamp(p - d * (r + 1), int2(0), m))));
        dst.write(a / (2.0 * B[2] + 1.0), gid);
    }
    kernel void dehaze(RT src [[texture(0)]], RT darkB [[texture(1)]], WT dst [[texture(2)]], constant float *P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 c = src.read(gid); float k = P[0], A = P[1], db = darkB.read(gid).r;
        if (k > 0.0) {
            float tr = max(0.25, 1.0 - 0.92 * k * min(db, min3(c.r, c.g, c.b) + 0.08) / A);
            c.rgb = saturate((c.rgb - A) / tr + A);
        } else { float hz = -k * 0.55 * (0.4 + 0.6 * db); c.rgb = c.rgb * (1.0 - hz) + A * 0.92 * hz; }
        dst.write(c, gid);
    }
    """

    private static let tone = """
    struct PartU { float kind, mode, invert, slice; float x0, y0, x1, y1; float rot, feather, lo, hi; float cr, cg, cb, tol; };
    struct MaskU { float amount, start, count, pad; float a[12]; };
    inline float partWeight(PartU p, float2 s, float2 size, float3 c, texture2d_array<float, access::sample> R) {
        float f = 0.0; int kind = int(p.kind);
        if (kind == 0) {
            float2 a = float2(p.x0, p.y0) * size, d = float2(p.x1, p.y1) * size - a;
            f = sm(1.0 - dot(s * size - a, d) / max(dot(d, d), 1e-6));
        } else if (kind == 1) {
            float2 q = (s - float2(p.x0, p.y0)) * size, r = max(float2(p.x1, p.y1) * size, 1e-4);
            float cs = cos(-p.rot), sn = sin(-p.rot);
            float d = length(float2(q.x * cs - q.y * sn, q.x * sn + q.y * cs) / r), fe = saturate(p.feather);
            f = d <= 1.0 - fe ? 1.0 : d >= 1.0 ? 0.0 : sm((1.0 - d) / max(1e-3, fe));
        } else if (kind == 2) { if (p.slice >= 0.0) f = R.sample(lin, s, uint(p.slice)).r; }
        else if (kind == 3) {
            float l = luma(c), fe = max(0.004, p.feather * 0.5);
            f = l < p.lo ? sm(1.0 - (p.lo - l) / fe) : l > p.hi ? sm(1.0 - (l - p.hi) / fe) : 1.0;
        } else if (kind == 4) {
            float3 k = float3(p.cr, p.cg, p.cb); float ty = luma(k), y = luma(c);
            float tol = 0.03 + p.tol * 0.35, fe = max(0.01, p.feather * 0.3);
            float d = length(float2(c.b - y - (k.b - ty), c.r - y - (k.r - ty))) + abs(y - ty) * 0.35;
            f = d <= tol ? 1.0 : d >= tol + fe ? 0.0 : sm(1.0 - (d - tol) / fe);
        }
        return p.invert > 0.5 ? 1.0 - f : f;
    }
    inline float maskWeight(constant MaskU &m, constant PartU *parts, float2 s, float2 size, float3 c, texture2d_array<float, access::sample> R) {
        float v = 0.0; int n = int(m.count), a = int(m.start);
        for (int i = 0; i < n; i++) {
            float q = partWeight(parts[a + i], s, size, c, R); int mode = int(parts[a + i].mode);
            v = i == 0 ? q : mode == 1 ? v * (1.0 - q) : mode == 2 ? v * q : max(v, q);
        }
        return v;
    }
    kernel void maskView(RT src [[texture(0)]], WT dst [[texture(1)]], texture2d_array<float, access::sample> R [[texture(2)]], constant float *G [[buffer(0)]],
                         constant MaskU *masks [[buffer(1)]], constant PartU *parts [[buffer(2)]], uint2 gid [[thread_position_in_grid]]) {
        float3 s = toSource((float2(gid) + 0.5) / float2(dst.get_width(), dst.get_height()), G);
        float w = s.z < 0.0 ? 0.0 : maskWeight(masks[0], parts, s.xy, float2(G_sw, G_sh), src.read(gid).rgb, R);
        dst.write(float4(w), gid);
    }
    inline float3 hsl2rgb(float h, float s, float l) {
        float c = (1.0 - abs(2.0 * l - 1.0)) * s; h = fmod(fmod(h, 360.0) + 360.0, 360.0) / 60.0;
        float x = c * (1.0 - abs(fmod(h, 2.0) - 1.0)); float3 r;
        if (h < 1.0) r = float3(c, x, 0); else if (h < 2.0) r = float3(x, c, 0); else if (h < 3.0) r = float3(0, c, x);
        else if (h < 4.0) r = float3(0, x, c); else if (h < 5.0) r = float3(x, 0, c); else r = float3(c, 0, x);
        return r + l - c / 2.0;
    }
    constant float bandH[9] = {0, 30, 60, 120, 180, 225, 270, 315, 360};
    // H: matiz[8], saturação[8], luminância[8], pb[8], grade 4x(vr vg vb s l)
    kernel void tone(RT src [[texture(0)]], WT dst [[texture(1)]], RT bLarge [[texture(2)]], RT bTex [[texture(3)]], texture2d_array<float, access::sample> R [[texture(4)]],
                     constant float *G [[buffer(0)]], constant MaskU *masks [[buffer(1)]], constant PartU *parts [[buffer(2)]],
                     constant float *T [[buffer(3)]], constant float *L [[buffer(4)]], constant float *H [[buffer(5)]], uint2 gid [[thread_position_in_grid]]) {
        float4 px = src.read(gid);
        if (px.a <= 0.0) { dst.write(float4(0), gid); return; }
        float3 o = px.rgb, c = o * T_ex;
        if (T_br > 0.0) c = 1.0 - pow(1.0 - saturate(c), 1.0 + T_br * 1.2); else if (T_br < 0.0) c = pow(saturate(c), 1.0 - T_br * 1.2);
        c = (c - 0.5) * T_ct + 0.5;
        c = saturate(c + T_wh * 0.25 * c * c + T_bl * 0.25 * (1.0 - c) * (1.0 - c));
        if (T_fade > 0.0) c = c * (1.0 - T_fade * 0.28) + T_fade * 0.12;
        float l0 = luma(o), big = 0.0;
        if (T_clar != 0.0 || T_localClar > 0.5) big = bLarge.read(gid).r;
        if (T_clar != 0.0) c += (l0 - big) * T_clar * 0.9;
        if (T_tex != 0.0) c += (l0 - bTex.read(gid).r) * T_tex * 1.4;
        if (T_hl != 0.0 || T_shd != 0.0) {
            float l = luma(c), hm = saturate((l - 0.45) / 0.55), sd = saturate((0.55 - l) / 0.55);
            c += T_hl * hm * hm * 0.45 + T_shd * sd * sd * 0.55;
        }
        c += float3(0.12, 0.02, -0.12) * T_temp + float3(0.04, -0.1, 0.04) * T_tint;
        if (T_hueOn > 0.5) {
            float Y = luma(c), I = dot(c, float3(0.596, -0.274, -0.322)), Q = dot(c, float3(0.211, -0.523, 0.312));
            float I2 = I * T_hueC - Q * T_hueS, Q2 = I * T_hueS + Q * T_hueC;
            c = float3(Y + 0.956 * I2 + 0.621 * Q2, Y - 0.272 * I2 - 0.647 * Q2, Y - 1.106 * I2 + 1.703 * Q2);
        }
        if (T_sat != 0.0 || T_vib != 0.0) {
            float l = luma(c), cur = max3(c.r, c.g, c.b) - min3(c.r, c.g, c.b);
            c = l + (c - l) * (1.0 + T_sat + T_vib * (1.0 - saturate(cur * 1.6)) * 0.9);
        }
        int nm = int(T_nmask);
        if (nm > 0) {
            float3 s = toSource((float2(gid) + 0.5) / float2(dst.get_width(), dst.get_height()), G); float2 size = float2(G_sw, G_sh);
            for (int i = 0; i < nm; i++) {
                constant MaskU &m = masks[i];
                float w = maskWeight(m, parts, s.xy, size, o, R) * m.amount;
                if (w < 0.002) continue;
                constant float *a = m.a;
                c *= exp2(a[2] * 2.0 * w);
                c = (c - 0.5) * (1.0 + a[3] * w * (a[3] > 0.0 ? 1.2 : 0.7)) + 0.5;
                float l = luma(c), hm = saturate((l - 0.45) / 0.55), sd = saturate((0.55 - l) / 0.55);
                c += (a[4] * hm * hm * 0.45 + a[5] * sd * sd * 0.55 + a[6] * 0.25 * l * l + a[7] * 0.25 * (1.0 - l) * (1.0 - l)) * w;
                c += float3(0.14, 0.0, -0.14) * a[0] * w + float3(0.04, -0.11, 0.04) * a[1] * w;
                c += (l0 - big) * a[8] * 1.1 * w;
                float k = a[9] * 0.3 * w;
                if (k > 0.0) c = (c - 0.85 * k) / (1.0 - k); else if (k < 0.0) c = c * (1.0 + k) - 0.85 * k;
                l = luma(c); c = l + (c - l) * (1.0 + a[10] * w);
            }
        }
        if (T_hslOn > 0.5 || T_bwOn > 0.5) {
            float mx = max3(c.r, c.g, c.b), mn = min3(c.r, c.g, c.b), d = mx - mn, hue = 0.0;
            if (d > 1e-5) {
                hue = mx == c.r ? 60.0 * (c.g - c.b) / d : mx == c.g ? 60.0 * ((c.b - c.r) / d + 2.0) : 60.0 * ((c.r - c.g) / d + 4.0);
                if (hue < 0.0) hue += 360.0;
            }
            int i = 7; for (int k = 0; k < 8; k++) if (hue >= bandH[k]) i = k;
            int j = (i + 1) % 8; float t = (hue - bandH[i]) / (bandH[i + 1] - bandH[i]);
            if (T_bwOn > 0.5) c = float3(luma(c) + mix(H[24 + i], H[24 + j], t) * d * 0.75);
            else if (d > 1e-5) {
                float l = (mx + mn) / 2.0, s = d / max(1e-5, 1.0 - abs(2.0 * l - 1.0));
                s = saturate(s * (1.0 + mix(H[8 + i], H[8 + j], t)));
                l = saturate(l + mix(H[16 + i], H[16 + j], t) * 0.3 * min(1.0, d * 2.5));
                c = hsl2rgb(hue + mix(H[i], H[j], t) * 30.0, s, l);
            }
        }
        if (T_pcOn > 0.5) c = float3(lutAt(L, 0, c.r), lutAt(L, 0, c.g), lutAt(L, 0, c.b));
        if (T_cvOn > 0.5) { c = float3(lutAt(L, 1, c.r), lutAt(L, 1, c.g), lutAt(L, 1, c.b)); c = float3(lutAt(L, 2, c.r), lutAt(L, 3, c.g), lutAt(L, 4, c.b)); }
        if (T_gradeOn > 0.5) {
            float l = saturate(luma(c)), soft = 0.35 + T_blend * 0.9, p = T_pivot;
            float ws = sm((p - l) / (p * soft) + 0.15), wh = sm((l - p) / ((1.0 - p) * soft) + 0.15);
            float W[4] = {ws, saturate(1.0 - ws - wh), wh, 1.0};
            float3 add = 0.0;
            for (int k = 0; k < 4; k++) { constant float *g = H + 32 + k * 5; add += float3(g[0], g[1], g[2]) * g[3] * W[k] * 0.55 + g[4] * W[k] * 0.22; }
            c += add;
        }
        if (T_filmK > 0.0) {
            float3 f = c;
            if (T_matOn > 0.5) f = float3(dot(f, float3(H[52], H[53], H[54])), dot(f, float3(H[55], H[56], H[57])), dot(f, float3(H[58], H[59], H[60])));
            if (T_fbwOn > 0.5) f = float3(dot(f, float3(H[61], H[62], H[63])));
            if (T_fcOn > 0.5) { f = float3(lutAt(L, 5, f.r), lutAt(L, 5, f.g), lutAt(L, 5, f.b)); f = float3(lutAt(L, 6, f.r), lutAt(L, 7, f.g), lutAt(L, 8, f.b)); }
            if (T_inv > 1.5) f = float3(0.04 + (1.0 - saturate(luma(f))) * 0.9);
            else if (T_inv > 0.5) f = float3(0.08, 0.05, 0.03) + float3(0.9, 0.62, 0.42) * (1.0 - saturate(f));
            c = mix(c, f, T_filmK);
        }
        if (T_splitA > 0.0) {
            float l = saturate(luma(c)), ws = (1.0 - l) * T_splitA, wh = l * T_splitA;
            c = c * (1.0 - ws - wh) + (float3(T_s0r, T_s0g, T_s0b) * l + c * 0.5) * ws + float3(T_s1r, T_s1g, T_s1b) * wh;
            c += l - luma(c);
        }
        if (T_mono > 0.0) c = mix(c, float3(luma(c)), T_mono);
        if (T_sepia > 0.0) c = mix(c, float3(dot(c, float3(0.393, 0.769, 0.189)), dot(c, float3(0.349, 0.686, 0.168)), dot(c, float3(0.272, 0.534, 0.131))), T_sepia);
        dst.write(float4(saturate(c), px.a), gid);
    }
    """

    private static let detail = """
    // P: nrL, nrC
    kernel void denoise(RT src [[texture(0)]], WT dst [[texture(1)]], RT bl [[texture(2)]], RT bc [[texture(3)]], constant float *P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 c = src.read(gid); float y = luma(c.rgb), y2 = y;
        if (P[0] > 0.0) { float b = bl.read(gid).r, e = min(1.0, abs(y - b) * 255.0 / (6.0 + 30.0 * (1.0 - P[0]))); y2 += (b - y) * P[0] * (1.0 - e * e); }
        float cb = c.b - y, cr = c.r - y;
        if (P[1] > 0.0) { float3 q = bc.read(gid).rgb; float yq = luma(q); cb = mix(cb, q.b - yq, P[1]); cr = mix(cr, q.r - yq, P[1]); }
        float r = cr + y2, b = cb + y2;
        dst.write(float4(saturate(float3(r, (y2 - 0.299 * r - 0.114 * b) / 0.587, b)), c.a), gid);
    }
    // P: quantidade, detalhe, máscara
    kernel void sharpen(RT src [[texture(0)]], WT dst [[texture(1)]], RT bl [[texture(2)]], constant float *P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 c = src.read(gid);
        float d = (luma(c.rgb) - bl.read(gid).r) * 255.0, lim = 6.0 + P[1] * 60.0, k = P[0] * 1.8;
        if (d > lim) d = lim + (d - lim) * P[1]; else if (d < -lim) d = -lim + (d + lim) * P[1];
        if (P[2] > 0.0) {
            int2 m = int2(src.get_width(), src.get_height()) - 1, p = int2(gid);
            float gx = bl.read(uint2(min(p + int2(1, 0), m))).r - bl.read(uint2(max(p - int2(1, 0), int2(0)))).r;
            float gy = bl.read(uint2(min(p + int2(0, 1), m))).r - bl.read(uint2(max(p - int2(0, 1), int2(0)))).r;
            k *= sm((length(float2(gx, gy)) * 255.0 - P[2] * 22.0) / (4.0 + P[2] * 10.0));
        }
        dst.write(float4(saturate(c.rgb + d * k / 255.0), c.a), gid);
    }
    """

    private static let finish = """
    inline float hash(int ix, int iy) {
        uint t = uint(ix) * 374761393u + uint(iy) * 668265263u; t = (t ^ (t >> 13)) * 1274126177u;
        return float(t ^ (t >> 16)) / 4294967296.0 - 0.5;
    }
    inline float noise(float2 p) {
        float2 i = floor(p), f = p - i; int x = int(i.x), y = int(i.y);
        return mix(mix(hash(x, y), hash(x + 1, y), f.x), mix(hash(x, y + 1), hash(x + 1, y + 1), f.x), f.y);
    }
    inline float vigWeight(float2 p, constant float *F) {
        float2 u = (p - float2(F_cx, F_cy)) / float2(F_sx, F_sy);
        u = float2(u.x * F_ca + u.y * F_sa, -u.x * F_sa + u.y * F_ca);
        int shape = int(F_shape); float d;
        if (shape == 3) d = abs(u.y); else if (shape == 4) d = abs(u.x);
        else { float2 a = abs(u) / float2(F_axx, F_ayy); d = pow(pow(a.x, F_pw) + pow(a.y, F_pw), 1.0 / F_pw) / F_norm; }
        float f = sm((d - F_start) / F_span);
        return F_invert > 0.5 ? 1.0 - f : f;
    }
    kernel void finish(RT src [[texture(0)]], WT dst [[texture(1)]], RT farB [[texture(2)]], RT nearB [[texture(3)]], constant float *F [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 px = src.read(gid); float3 c = px.rgb; float2 p = float2(gid) + 0.5;
        if (F_grain > 0.0) {
            // grão em coordenadas da foto original: igual em qualquer tamanho
            float2 q = p / F_scale;
            float n = noise(p / F_cell) * (1.0 - F_rough * 0.6) + hash(int(q.x) * 7 + 13, int(q.y) * 11 + 5) * F_rough * 0.6;
            float l = luma(c); c += n * F_grain * 0.34 * sqrt(max(0.05, l * (1.0 - l) * 4.0));
        }
        if (F_vig != 0.0) {
            float a = F_vig, f = vigWeight(p, F); int style = int(F_style);
            if (f > 0.0) {
                if (style == 3) { c = mix(c, nearB.read(gid).rgb, min(1.0, f * 2.0)); c = mix(c, farB.read(gid).rgb, max(0.0, f * 2.0 - 1.0)); }
                else if (style == 2) c = mix(c, float3(F_cr, F_cg, F_cb), abs(a) * f * 0.92);
                else {
                    float l = luma(c);
                    if (a > 0.0) {
                        float k = 1.0 - a * f * 0.9 * (1.0 - F_high * l * l);
                        if (style == 1) c = l * k + (c - l) * k * (1.0 + a * f * 0.25); else c *= k;
                    } else {
                        float k = -a * f * 0.85;
                        if (style == 1) c = l + (1.0 - l) * k + (c - l) * (1.0 - k * 0.5); else c += (1.0 - c) * k;
                    }
                }
            }
        }
        dst.write(float4(saturate(c), px.a), gid);
    }
    kernel void hotPass(RT src [[texture(0)]], WT dst [[texture(1)]], uint2 gid [[thread_position_in_grid]]) { float v = saturate((luma(src.read(gid).rgb) - 0.72) / 0.28); dst.write(float4(v * v), gid); }
    // P: halação, vazamento, cor(3), direita
    kernel void glow(RT src [[texture(0)]], WT dst [[texture(1)]], RT hot [[texture(2)]], constant float *P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 px = src.read(gid); float3 c = px.rgb;
        if (P[0] > 0.0) c += (1.0 - c) * min(1.0, hot.read(gid).r * P[0] * float3(1.6, 0.45, 0.12));
        if (P[1] > 0.0) {
            float2 uv = float2(gid) / float2(src.get_width(), src.get_height()); float u = P[5] > 0.5 ? 1.0 - uv.x : uv.x;
            float w = exp(-(u * 3.2) * (u * 3.2)) * (0.65 + 0.35 * sin(uv.y * 5.0 + 1.3)) * P[1];
            c = 1.0 - (1.0 - c) * (1.0 - float3(P[2], P[3], P[4]) * w);
        }
        dst.write(float4(saturate(c), px.a), gid);
    }
    kernel void premul(RT src [[texture(0)]], WT dst [[texture(1)]], uint2 gid [[thread_position_in_grid]]) { float4 c = src.read(gid); dst.write(float4(saturate(c.rgb) * c.a, c.a), gid); }
    """

    private static let comic = """
    kernel void inkEdge(RT s [[texture(0)]], WT dst [[texture(1)]], constant float *P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int2 m = int2(s.get_width(), s.get_height()) - 1, p = int2(gid);
        if (p.x < 1 || p.y < 1 || p.x >= m.x || p.y >= m.y) { dst.write(float4(0), gid); return; }
        #define S(X, Y) s.read(uint2(p + int2(X, Y))).r
        float gx = -S(-1, -1) - 2.0 * S(-1, 0) - S(-1, 1) + S(1, -1) + 2.0 * S(1, 0) + S(1, 1);
        float gy = -S(-1, -1) - 2.0 * S(0, -1) - S(1, -1) + S(-1, 1) + 2.0 * S(0, 1) + S(1, 1);
        dst.write(float4(saturate((length(float2(gx, gy)) * P[1] - P[0]) / (P[0] * 0.8))), gid);
    }
    kernel void dilate(RT s [[texture(0)]], WT dst [[texture(1)]], constant float *B [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int2 m = int2(s.get_width(), s.get_height()) - 1, d = int2(int(B[0]), int(B[1])), p = int2(gid);
        int r = int(B[2]); float f = B[2] - float(r), v = s.read(gid).r;
        for (int i = 1; i <= r; i++) v = max3(v, s.read(uint2(clamp(p + d * i, int2(0), m))).r, s.read(uint2(clamp(p - d * i, int2(0), m))).r);
        if (f > 0.0) v = max3(v, f * s.read(uint2(clamp(p + d * (r + 1), int2(0), m))).r, f * s.read(uint2(clamp(p - d * (r + 1), int2(0), m))).r);
        dst.write(float4(v), gid);
    }
    inline float dotInk(float2 p, float cov, float cell, float ang) {
        float c = cos(ang), s = sin(ang); float2 u = float2(p.x * c + p.y * s, -p.x * s + p.y * c);
        float2 k = (floor(u / cell) + 0.5) * cell;
        return saturate(cell * 0.62 * sqrt(saturate(cov)) - distance(u, k) + 0.5);
    }
    inline float3 post(float3 c, float n) { return round(c * n) / n; }
    // P: efeito, k, D, célula, linhas
    kernel void comicFX(RT src [[texture(0)]], WT dst [[texture(1)]], RT ink [[texture(2)]], RT soft [[texture(3)]], constant float *P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float4 px = src.read(gid); float3 c = px.rgb, o = c; float L = luma(c), D = P[2], cell = P[3], ln = 1.0 - ink.read(gid).r;
        float2 p = float2(gid) + 0.5; int fx = int(P[0]); int mxX = int(src.get_width()) - 1;
        if (fx <= 1) {
            o = post(c, fx == 1 ? 2.0 : 4.0);
            if (fx == 1) o *= 1.0 - dotInk(p, saturate((0.75 - L) * 1.3), cell, M_PI_F / 12.0) * 0.55;
            else if (L < 0.4) o *= 1.0 - dotInk(p, (0.4 - L) * 1.6, cell * 0.8, M_PI_F / 4.0) * 0.35;
            o *= ln;
        } else if (fx == 2) {
            float v = L > 0.7 ? 1.0 : L > 0.3 ? 1.0 - dotInk(p, (0.7 - L) * 1.7, cell * 0.75, M_PI_F / 4.0) : 0.06; o = float3(v * ln);
        } else if (fx == 3) {
            float K = 1.0 - max3(c.r, c.g, c.b); float3 q = K < 1.0 ? (1.0 - c - K) / (1.0 - K) : float3(0);
            float dk = 1.0 - dotInk(p, K, cell, 0.7854);
            o = float3(1.0 - dotInk(p, q.x, cell, 0.2618), (1.0 - dotInk(p, q.y, cell, 1.309)) * 250.0 / 255.0, (1.0 - dotInk(p, q.z, cell, 0.0)) * 238.0 / 255.0) * dk;
        } else if (fx == 4) {
            float s = max(3.0, D / 220.0);
            float h1 = L < 0.45 && fmod(p.x + p.y, s) < max(1.0, s * (0.45 - L) * 1.4) ? 0.7 : 0.0;
            float h2 = L < 0.22 && fmod(p.x - p.y + 16384.0 * s, s) < max(1.0, s * 0.5) ? 0.7 : 0.0;
            o = ((1.0 - max3(1.0 - ln, h1, h2)) * 0.97 + 0.03) * float3(250.0, 246.0, 236.0) / 255.0;
        } else if (fx == 5) {
            float red = saturate((c.r - max(c.g, c.b) - 0.18) * 3.0), l = L > 0.5 ? 1.0 : L > 0.22 ? 0.55 : 0.0;
            o = float3(mix(l, c.r, red), l * (1.0 - red), l * (1.0 - red)) * ln;
        } else if (fx == 6) {
            float l = max(0.02, L), q = min(1.0, (floor(l * 4.0) + 0.6) / 4.0);
            o = saturate(q + (saturate(c * q / l) - q) * 1.35) * ln;
        } else if (fx == 7) {
            float v = pow(saturate(L / max(0.02, soft.read(gid).r)), 1.2 + P[4]); o = v * float3(248.0, 246.0, 240.0) / 255.0;
        } else if (fx == 8) {
            o.r = src.read(uint2(min(mxX, int(gid.x) + max(1, int(round(D / 600.0)))), gid.y)).r;
            float m = (o.r + o.g + o.b) / 3.0; o = post(m + (o - m) * float3(0.7, 0.7, 0.6), 4.0);
            float d = dotInk(p, saturate((0.7 - L) * 1.2), cell, M_PI_F / 4.0) * 0.4;
            o = (float3(0.94, 0.9, 0.74) * (1.0 - d) * o + float3(0.06, 0.07, 0.06)) * ln;
        } else if (fx == 9) {
            float off = max(1.0, D / 500.0); float lp = luma(src.read(uint2(min(mxX, int(gid.x + off)), gid.y)).rgb);
            float dp = dotInk(p + float2(off, 0), saturate((1.0 - lp) * 0.9 + (c.r - c.b) * 0.4), cell * 0.8, 0.26);
            float db = dotInk(p, saturate((1.0 - L) * 0.9 + (c.b - c.r) * 0.4), cell * 0.8, 1.31);
            o = (1.0 - dp * (1.0 - float3(1, 0.28, 0.69))) * (1.0 - db * (1.0 - float3(0, 0.47, 0.75))) * 0.97 + 0.02;
        } else if (fx == 10) {
            float paper = 0.98 + hash(int(gid.x), int(gid.y)) * 0.04, e = 1.0 - (1.0 - ln) * 0.35; float3 v = soft.read(gid).rgb;
            o = saturate((post(v, 6.0) * 0.85 + v * 0.15) * e * paper + float3(0.03, 0.03, 0.02));
        } else if (fx == 11) {
            float per = max(3.0, cell * 0.9), wv = sin((p.y + sin(p.x / (per * 6.0)) * per * 0.8) * (2.0 * M_PI_F / per)) * 0.5 + 0.5;
            o = (min(wv < L * 1.1 - 0.05 ? 1.0 : 0.0, ln) * 0.92 + 0.04) * float3(248.0, 240.0, 226.0) / 255.0;
        } else {
            float e = saturate((1.0 - ln) * 1.2 + soft.read(gid).r * 1.6); float mx = max(max3(c.r, c.g, c.b), 0.05);
            o = saturate(c * 0.12 + e * (0.35 + c / mx * 0.75));
        }
        dst.write(float4(saturate(mix(c, o, P[1])), px.a), gid);
    }
    """
}
