shader_type spatial;
render_mode blend_mix, depth_prepass_alpha, specular_schlick_ggx;

uniform vec3 deep_color : source_color = vec3(0.008, 0.13, 0.19);
uniform vec3 sky_color : source_color = vec3(0.82, 0.44, 0.27);
uniform vec3 shallow_color : source_color = vec3(0.06, 0.36, 0.38);
uniform float wave_speed = 0.55;
uniform float opacity = 0.84;

varying vec3 world_pos;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), f.x),
			mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), f.x), f.y);
}

// 细碎波面：三层高频噪声小波 + 微正弦，尺度小、起伏弱
float wheight(vec2 p, float t) {
	float h = 0.0;
	h += vnoise(p * 2.1 + vec2(t * 0.50, t * 0.32)) * 0.42;
	h += vnoise(p * 4.6 - vec2(t * 0.40, -t * 0.45)) * 0.26;
	h += vnoise(p * 9.5 + vec2(-t * 0.60, t * 0.50)) * 0.14;
	h += sin(p.x * 2.6 + t * 1.4) * 0.03;
	h += sin(p.y * 3.1 - t * 1.1 + p.x * 0.8) * 0.03;
	return h;
}

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 wp = world_pos.xz;
	float t = TIME * wave_speed;
	float e = 0.22;
	float h0 = wheight(wp, t);
	float hx = wheight(wp + vec2(e, 0.0), t);
	float hz = wheight(wp + vec2(0.0, e), t);
	// 世界空间波纹法线 -> 视图空间（扰动减弱，碎光靠 PBR 高光）
	vec3 wn = normalize(vec3((h0 - hx) * 1.1, 1.0, (h0 - hz) * 1.1));
	NORMAL = normalize((VIEW_MATRIX * vec4(wn, 0.0)).xyz);

	vec3 view = normalize(-VERTEX); // 视图空间下指向相机
	float fres = pow(1.0 - max(dot(view, NORMAL), 0.0), 4.0);
	fres = mix(0.05, 1.0, fres);

	// 基底深青蓝，天空色只在掠射角淡淡带入
	vec3 col = mix(deep_color, shallow_color, h0 * 0.40);
	col = mix(col, sky_color, fres * 0.50);
	// 细碎闪点（范围小、强度低）
	float sparkle = smoothstep(0.92, 1.08, h0 + vnoise(wp * 10.0 + t * 0.8) * 0.15);
	col += vec3(1.0, 0.70, 0.40) * sparkle * 0.16;

	ALBEDO = col;
	ALPHA = opacity;
	ROUGHNESS = 0.08; // 低粗糙：太阳高光收成一条碎光路
	SPECULAR = 0.9;
	METALLIC = 0.0;
}
