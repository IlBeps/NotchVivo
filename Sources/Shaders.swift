/// Effetti scritti in un sottoinsieme comune a Metal e GLSL.
enum Shaders {
    static let header = """
    #include <metal_stdlib>
    using namespace metal;
    #define ATAN atan2

    """

    static let effects = """
    // A = (larghezza, altezza, tempo, avanzamento 0..1)
    // B = (tipo, centro notch x, larghezza notch, altezza notch)
    // C = colore dell'effetto

    float hash21(float2 p) {
        float3 q = fract(float3(p.x, p.y, p.x) * 0.1031);
        q += dot(q, q.yzx + 33.33);
        return fract((q.x + q.y) * q.z);
    }

    float noise2(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        float a = hash21(i);
        float b = hash21(i + float2(1.0, 0.0));
        float c = hash21(i + float2(0.0, 1.0));
        float d = hash21(i + float2(1.0, 1.0));
        return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
    }

    float fbm(float2 p) {
        float v = 0.0;
        float a = 0.5;
        for (int i = 0; i < 4; i++) {
            v += a * noise2(p);
            p = p * 2.03 + float2(17.1, 9.2);
            a *= 0.5;
        }
        return v;
    }

    // Il buio si stacca dai bordi e scorre dentro il notch.
    float4 suck(float2 p, float4 A, float4 B) {
        float t = A.z;
        float pr = A.w;
        float2 c = float2(B.y, B.w * 0.4);
        float2 q = float2((p.x - c.x) / (A.x * 0.5), max(p.y - c.y, 0.0) / A.y);
        // Vicino al notch l'imbuto si stringe.
        float squeeze = smoothstep(0.35, 0.95, pr);
        q.x *= 1.0 + squeeze * 2.2 * exp(-q.y * 3.0);
        float r = length(q) + 0.0001;
        float th = ATAN(q.y, q.x);
        // Vortice leggero, più forte verso il centro.
        float swirl = th + (0.55 * pr) * exp(-r * 1.5);
        float flow = log(r + 0.04);
        float big = fbm(float2(swirl * 3.0, flow * 1.1 + t * 1.6));
        float thin = fbm(float2(swirl * 17.0, flow * 0.9 + t * 2.6));

        float e = clamp((pr - 0.07) / 0.83, 0.0, 1.0);
        e = pow(e, 1.35);   // partenza lenta, finale invariato
        e = e * e * (3.0 - 2.0 * e);
        float R = mix(1.72, -0.13, e);
        float wild = 0.25 + 0.75 * clamp(R, 0.0, 1.0);
        float edge = R + ((big - 0.47) * 0.75 + (thin - 0.47) * 0.45) * wild;
        float inside = edge - r;
        float dark = smoothstep(-0.04, 0.20, inside);
        // Filamenti che restano indietro e vengono trascinati dentro.
        float wisps = smoothstep(0.50, 0.75, thin) * smoothstep(-0.55, 0.0, inside);
        dark = max(dark, wisps * 0.55 * step(0.001, e) * (1.0 - smoothstep(0.88, 0.98, pr)));
        dark *= smoothstep(0.0, 0.07, pr);

        // Bordo luminoso freddo, appena accennato.
        float rim = exp(-abs(inside + 0.02) * 16.0) * smoothstep(0.08, 0.3, pr) * (1.0 - smoothstep(0.84, 0.97, pr));
        float3 glow = mix(float3(0.25, 0.35, 0.95), float3(0.62, 0.40, 1.0), big) * rim * 0.42;
        // Lampo dentro il notch quando ha inghiottito tutto.
        float2 dn = float2(max(abs(p.x - B.y) - B.z * 0.5, 0.0), max(p.y - B.w, 0.0));
        float pop = smoothstep(0.80, 0.87, pr) * (1.0 - smoothstep(0.87, 1.0, pr));
        glow += float3(0.45, 0.42, 1.0) * exp(-length(dn) / 22.0) * pop * 0.8;

        float a = clamp(dark + max(glow.x, max(glow.y, glow.z)) * 0.6, 0.0, 1.0);
        return float4(glow, a);
    }

    // Onda di luce attaccata al bordo: dall'angolo in basso a sinistra (MagSafe) fino al notch.
    float4 wave(float2 p, float4 A, float4 B, float4 C) {
        float H = A.y;
        float t = A.z;
        float back = step(1.5, B.x);
        float K = 46.0;
        float notchL = B.y - B.z * 0.5;
        float arc = K * 1.5708;
        float L = (H - K) + arc + (notchL - K);

        // s = strada percorsa lungo il bordo, d = distanza dal bordo.
        // La curva è larga perché l'onda giri morbida; lo spicchio esterno resta pieno.
        float s;
        float d;
        if (p.x < K && p.y < K) {
            float2 v = float2(K, K) - p;
            d = max(K - length(v), 0.0);
            s = (H - K) + ATAN(v.y, max(v.x, 0.0001)) * K;
        } else if (p.x < p.y) {
            d = p.x;
            s = H - p.y;
        } else {
            d = p.y;
            s = (H - K) + arc + (p.x - K);
        }

        float u = mix(s, L - s, back);
        // Andata: arriva al notch a 0.68. Ritorno: parte subito dal notch.
        float k = mix(A.w / 0.68, A.w / 0.86, back);
        float head = (L + 60.0) * k * k * (3.0 - 2.0 * min(k, 1.0)) - 30.0;
        float behind = head - u;

        // Fronte arrotondato, coda lunga che si assottiglia.
        float front = smoothstep(-40.0, 120.0, behind);
        float tail = exp(-max(behind - 110.0, 0.0) / (L * 0.20));
        float env = front * tail * (1.0 - smoothstep(L - 4.0, L + 26.0, s));
        float ripple = 0.72 + 0.28 * sin(behind * 0.021 - t * 3.0);
        float tall = 34.0 * env * ripple;

        float inside = tall - d;
        float body = smoothstep(-2.5, 5.0, inside) * (0.40 + 0.60 * exp(-d / 9.0));
        float crest = exp(-inside * inside / 14.0) * smoothstep(2.0, 12.0, tall) * 0.55;
        float halo = exp(-max(-inside, 0.0) / 16.0) * 0.32;

        float3 tint = C.xyz;
        float3 pale = mix(tint, float3(1.0, 1.0, 1.0), 0.6);
        float3 col = (tint * (body + halo) + pale * crest) * smoothstep(0.03, 0.28, env);

        // Bagliore morbido attorno al notch: all'arrivo (andata) o alla partenza (ritorno).
        float2 dn = float2(max(abs(p.x - B.y) - B.z * 0.5, 0.0), max(p.y - B.w, 0.0));
        float since = mix(A.w - 0.62, A.w, back);
        float bloom = smoothstep(0.0, 0.08, since) * exp(-max(since - 0.08, 0.0) * 9.0);
        col += (tint * exp(-length(dn) / 24.0) + pale * 0.5 * exp(-length(dn) / 5.0)) * bloom;

        col *= 1.0 - smoothstep(0.88, 1.0, A.w);
        col = clamp(col, 0.0, 1.0);
        return float4(col, max(col.x, max(col.y, col.z)));
    }

    float4 effect(float2 p, float4 A, float4 B, float4 C) {
        if (B.x < 0.5) { return suck(p, A, B); }
        return wave(p, A, B, C);
    }

    """

    static let entry = """
    struct Varying {
        float4 position [[position]];
        float2 uv;
    };

    vertex Varying fullscreen(uint id [[vertex_id]]) {
        float2 corner = float2(float((id << 1) & 2), float(id & 2));
        Varying out;
        out.position = float4(corner.x * 2.0 - 1.0, 1.0 - corner.y * 2.0, 0.0, 1.0);
        out.uv = corner;
        return out;
    }

    fragment float4 paint(Varying in [[stage_in]], constant float4 *u [[buffer(0)]]) {
        return effect(in.uv * u[0].xy, u[0], u[1], u[2]);
    }
    """
}
