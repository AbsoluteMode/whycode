// The grain of a task card, drawn on the GPU: one pass per pixel instead of thousands of
// circles a frame on the CPU. It follows GrainField in GrainWindow.swift step for step;
// change the two together.
#include <metal_stdlib>
using namespace metal;

static float grainHash(float2 p) {
    return fract(sin(p.x * 127.1 + p.y * 311.7) * 43758.5453);
}

static float grainNoise(float2 p) {
    float2 cell = floor(p);
    float2 f = p - cell;
    f = f * f * (3.0 - 2.0 * f);
    float top = mix(grainHash(cell), grainHash(cell + float2(1, 0)), f.x);
    float bottom = mix(grainHash(cell + float2(0, 1)), grainHash(cell + float2(1, 1)), f.x);
    return mix(top, bottom, f.y);
}

static float grainFbm(float2 p) {
    float amplitude = 0.5, sum = 0.0;
    for (int i = 0; i < 4; i++) {
        sum += amplitude * grainNoise(p);
        p = p * 2.03 + float2(17.3, 9.1);
        amplitude *= 0.5;
    }
    return sum;
}

static float grainLight(float2 at, float2 size, float t, float phase, float3 calm, float2 pointer, float pull, float3 drift) {
    float2 n = at / size.y;
    // Turned and moved by the task's seed: the same noise, seen from another place.
    float2 m = float2(n.x * cos(drift.z) - n.y * sin(drift.z) + drift.x, n.x * sin(drift.z) + n.y * cos(drift.z) + drift.y);
    float warpX = grainFbm(float2(m.x * 1.1 + t * 0.42, m.y * 1.1 - t * 0.33));
    float warpY = grainFbm(float2(m.x * 1.1 - t * 0.37 + 5.2, m.y * 1.1 + t * 0.45 + 5.2));
    float field = smoothstep(0.2, 0.72, grainFbm(float2(m.x * 1.3 + 2.4 * warpX + t * 0.22, m.y * 1.3 + 2.4 * warpY + t * 0.13)));
    float light = field;
    if (phase > 2.5) {
        // Needs you: gathered toward the bottom-right corner, almost still.
        float2 from = (size - at) / size.y;
        float corner = 1.0 - smoothstep(0.05, 1.5, length(from));
        light = field * 0.45 + (1.0 - field * 0.45) * corner;
    } else if (phase > 1.5) {
        // In review: a band sweeps across.
        float band = fmod(t * 1.6, size.x / size.y + 1.4) - 0.7;
        float d = (n.x - band) / 0.22;
        light = max(field * 0.8, exp(-d * d));
    }
    float quiet = 1.0;
    if (calm.x > 0.0) quiet = 0.2 + 0.8 * smoothstep(calm.x - 8.0, calm.x + 46.0, at.y);
    if (calm.y > 0.0) quiet = min(quiet, 0.2 + 0.8 * smoothstep(calm.y - 8.0, calm.y + 40.0, size.y - at.y));
    light = max(light, calm.z) * quiet;
    if (pull > 0.001) {
        float2 d = at - pointer;
        float lift = pull * exp(-dot(d, d) / (2.0 * 58.0 * 58.0)) * (0.1 + 0.9 * quiet);
        light += (1.0 - light) * lift * 0.85;
    }
    return light;
}

[[ stitchable ]] half4 grain(float2 position, half4 current, float2 size, float t, float phase,
                             float3 first, float3 second, float3 ground, float dark,
                             float3 calm, float2 pointer, float pull, float3 drift) {
    const float pitch = 4.8, rowHeight = 4.8 * 0.866;
    // The lattice sways; undo the sway to find which dots can cover this pixel.
    float2 q = position;
    for (int i = 0; i < 2; i++) {
        q = position + pitch * 1.5 * float2(sin(q.y / (pitch * 9.0) + t * 0.9), cos(q.x / (pitch * 11.0) - t * 0.7));
    }
    float baseRow = floor(q.y / rowHeight - 0.5);
    float3 color = ground;
    for (int dr = 0; dr <= 1; dr++) {
        float row = baseRow + float(dr);
        float shift = fmod(fabs(row), 2.0) < 0.5 ? 0.0 : pitch / 2.0;
        float baseColumn = floor((q.x - shift) / pitch - 0.5);
        for (int dc = 0; dc <= 1; dc++) {
            float column = baseColumn + float(dc);
            float2 at = float2((column + 0.5) * pitch + shift, (row + 0.5) * rowHeight);
            float2 center = at - pitch * 1.5 * float2(sin(at.y / (pitch * 9.0) + t * 0.9), cos(at.x / (pitch * 11.0) - t * 0.7));
            float distance = length(position - center);
            if (distance > pitch * 0.43 + 0.5) continue;
            float light = grainLight(at, size, t, phase, calm, pointer, pull, drift);
            if (light <= 0.02) continue;
            float edge = min(min(center.x, size.x - center.x), min(center.y, size.y - center.y));
            float fade = smoothstep(0.0, 5.0, edge);
            float radius = pitch * 0.43 * pow(light, 0.45);
            float cover = clamp(radius - distance + 0.5, 0.0, 1.0) * (0.12 + 0.88 * light) * fade;
            if (cover <= 0.0) continue;
            float hue = fmod(fmod(column + row * 2.0, 3.0) + 3.0, 3.0);
            float3 third = (first + second) / 2.0 * 0.6 + 0.4;
            float3 base = hue < 0.5 ? first : (hue < 1.5 ? second : third);
            float3 dot = dark > 0.5 ? base + (1.0 - base) * (light * light * 0.3) : base * (0.74 - 0.16 * light);
            color = mix(color, dot, cover);
        }
    }
    return half4(half3(color), 1.0h) * current.a;
}

// The six-second rest cycle and paired waves share one lattice. Keep the seams
// stationary through transitions, including a stop during the rising wave.
static float bell(float v) { return exp(-v * v); }

[[ stitchable ]] half4 agentGrain(float2 position, half4 current, float2 size, float4 wave,
                                  float3 first, float3 second, float dark) {
    const float pitch = 4.8, rowHeight = pitch * 0.866;
    float angle = wave.x, amount = wave.y, breath = wave.z, separation = wave.w;
    float3 color = float3(current.rgb);
    float baseRow = floor((position.y - 2.3 * cos((position.x - size.x * 0.5) * 0.033
                         + 0.28 * sin(angle))) / rowHeight - 0.5);
    for (int dr = 0; dr <= 1; dr++) {
        float row = baseRow + dr;
        float y = (row + 0.5) * rowHeight;
        float offset = 1.6 * sin(y * 0.036 + 0.23 * sin(angle));
        float shift = fmod(abs(row), 2.0) < 0.5 ? 0.5 : 1.0;
        float col = round((position.x - offset) / pitch - shift);
        float x = (col + shift) * pitch;
        float X = x - size.x * 0.5, Y = y - size.y * 0.5 - 8.0;
        float2 center = float2(x + offset, y + 2.3 * cos(X * 0.033 + 0.28 * sin(angle)));
        float distance = length(center - position);
        if (distance > 2.4) continue;
        float v = Y - 1.6 * sin(0.028 * X + angle - 0.21 * X / 120.0) * (0.5 + 0.5 * breath);
        float rest = bell(X / (75 + 12 * breath)) * (0.32 + 0.19 * breath)
                   * (0.72 * bell(v / (6 + 2.7 * breath)) + 0.28 * bell(v / 21));
        float light = rest;
        if (amount > 0) {
            float left = bell((X + separation) / 43) * bell((Y - 10 * sin(2 * angle - X * 0.023)) / 15);
            float right = bell((X - separation) / 43) * bell((Y + 10 * sin(2 * angle + X * 0.023)) / 15);
            light = mix(rest, 0.85 * (left + right), amount);
        }
        float clear = smoothstep(0.0, 16.0, size.y * 0.5 - 56.0 - abs(Y));
        float b = 0.05 + clear * (0.055 + light);
        float coverage = saturate((2.1 * sqrt(b) - distance) * 2.0 + 0.5);
        float edge = min(min(x, size.x - x), min(y, size.y - y));
        float opacity = (0.11 + 0.98 * b) * (0.32 + 0.68 * clear) * smoothstep(0.0, 7.0, edge);
        float hue = fmod(abs(col + row * 2), 3.0);
        float3 tint = hue < 0.5 ? first : hue < 1.5 ? second : (first + second) * 0.3 + 0.4;
        color = mix(color, dark > 0.5 ? tint : tint * 0.58, coverage * opacity);
    }
    return half4(half3(color), current.a);
}

// Worker states share one lattice. All geometry is in points relative to its centre.
static float workerLine(float2 p, float2 a, float2 b) {
    float2 d = b - a;
    return length(p - a - d * saturate(dot(p-a,d) / dot(d,d)));
}

static float workerBell(float x) { return exp(-x*x); }

static float workerGlyph(float2 p, float state, float t) {
    float2 q = abs(p);
    float d = 100;
    if (state == 3) { // Waiting on a peer or a queued edit.
        float a = t * 1.0472 + .93, h = a / 12 - 1.11;
        d = min(abs(length(p)-34), min(workerLine(p, 0, float2(sin(a),-cos(a))*24),
                                        workerLine(p, 0, float2(sin(h),-cos(h))*15)));
    } else if (state == 4) {
        d = workerLine(float2(q.x,p.y), float2(11,-21), float2(11,21))-2;
    } else if (state == 5) { // The hook and detached dot of the question mark.
        float2 r = p - float2(0,-14);
        d = p.y <= -14 || p.x >= 10 ? abs(length(r) - 16) : 100;
        d = min(d, workerLine(p, float2(12,-3), float2(0,7)));
        d = min(d, workerLine(p, float2(0,7), float2(0,12)));
        d = min(d,length(p-float2(0,26))-1.4) - 1.25;
    } else if (state == 6) { // Rounded envelope, folded flap and lower seams.
        float2 corner = q - float2(28,17);
        d = abs(length(max(corner,0.0)) + min(max(corner.x,corner.y),0.0) - 6);
        float2 halfp = float2(q.x,p.y);
        d = min(d,workerLine(halfp, float2(0,4), float2(32,-20)));
        d = min(d,workerLine(halfp, float2(12,-4), float2(31,20)));
    } else if (state == 7) {
        d = min(workerLine(p,float2(-26,0),float2(-8,18)),
                workerLine(p,float2(-8,18),float2(27,-22))) - 1.5;
    }
    return 1.0 - smoothstep(1.7,4.2,d);
}

static float workerLight(float2 p, float state, float t, float hot) {
    float x = p.x, y = p.y;
    if (state == 0) {
        float r = 67 + 31*cos(t*1.7), dy = 10*sin(t*1.7+x*.02);
        return .92*(workerBell((x-r)/52)*workerBell((y+dy)/21) +
                    workerBell((x+r)/52)*workerBell((y-dy)/21));
    }
    if (state == 1) {
        float n = sin(x*.024-t*1.75)+.48*cos(x*.036-t*2.21);
        return (.62+.23*cos(x*.024-t*1.75)+.18*sin(x*.038+y*.046-t*.95))*workerBell((y-n*17)/33)
             + .45*workerBell((y+18*cos(x*.033-t*2.2))/14);
    }
    if (state == 2) {
        float tilt = x+y*.29-sin(t*1.52)*145;
        return (workerBell(tilt/12)+.36*workerBell((tilt+20*cos(t*1.52))/42)+.1)*workerBell(y/43);
    }
    if (state == 5 || state == 6) {
        float v = abs(x), side = smoothstep(44.0,80.0,v);
        float wave = (.26+.18*cos(v*.054+t*2.35)+.14*hot)*workerBell((y-13*sin(t*1.3+v*.025))/19);
        if (state == 6) wave += .32*workerBell((length(p*float2(1,1.4))-55-fract(t*.39)*88)/7)*workerBell(y/31);
        return wave*side*(1-.45*v/169) + .09*workerBell(length(p)/64);
    }
    return .09*workerBell(y/18);
}

[[ stitchable ]] half4 workerField(float2 position, half4 current, float2 size, float t,
                                     float3 states, float3 first, float3 second, float dark,
                                     float hot, float3 pointer, float motion, float compact) {
    float3 ground = dark > .5 ? float3(.071,.071,.075) : float3(.953,.953,.941);
    float2 origin = float2(size.x*.5, size.y-99);
    float scale = compact > .5 ? .34 : 1.0;
    if (compact > .5) origin = size*.5;
    float2 p = (position-origin)/scale;
    float age = states.z;
    float delay = states.y == 7 ? .24*saturate((p.x+42)/84) : .22*saturate(1-abs(p.x)/148);
    float blend = smoothstep(delay,delay+.46,age);
    float pulse = 4*blend*(1-blend);
    float floating = mix(float(states.x==5 || states.x==6), float(states.y==5 || states.y==6),blend);
    p.y += floating*(sin(t*2.35)*1.8*motion+hot*4.6)*workerBell(length(p)/65);
    p.x *= 1+.08*pulse;
    p += motion*float2(.85*sin(p.y*.039+t*.91), .96*cos(p.x*.021-t*.8))*smoothstep(42.0,78.0,abs(p.x));
    float2 delta = position-pointer.xy;
    float pull = pointer.z * exp(-dot(delta,delta)/2650) * smoothstep(45.0,80.0,abs(p.x));
    p += delta * pull * .14;
    const float pitch = 4.45;
    float row = round(p.y/pitch);
    float shift = fmod(abs(row),2.0)*.5;
    float col = round(p.x/pitch-shift);
    float2 cell = float2(col+shift,row)*pitch;
    float glyph = workerGlyph(cell,states.y,t);
    float light = compact > .5 ? 0 : workerLight(cell,states.y,t,hot);
    if (blend < 1) {
        glyph = mix(workerGlyph(cell,states.x,t),glyph,blend);
        light = mix(workerLight(cell,states.x,t,hot),light,blend);
    }
    float quiet = 1-smoothstep(33.0,64.0,abs(cell.y));
    float b = (.14+.047*sin(cell.x*.035+t*.7+sin(cell.y*.036)) + (light+.12*pull)*quiet)*(.32+.68*quiet);
    if (compact > .5) b = 0;
    b = saturate(b + glyph*(.9+.08*cos(t*2.4)+.25*hot)+pulse*.05*quiet);
    float radius = mix(1.97,2.12,glyph)*sqrt(b);
    float aa = compact > .5 ? 1.0 : .45;
    float cover = (1-smoothstep(radius-aa,radius+aa,length(p-cell)))*(.09+.91*b);
    float hue = fmod(fmod(col+row*2,3.0)+3.0,3.0);
    float3 base = hue < .5 ? first : (hue < 1.5 ? second : (first+second)*.30+.4);
    float3 ink = dark > .5 ? base+(1-base)*b*b*.26 : base*.56;
    if (compact > .5) return half4(half3(ink)*half(cover),half(cover))*current.a;
    return half4(half3(mix(ground,ink,cover)),1)*current.a;
}
