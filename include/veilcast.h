#ifndef VEILCAST_H
#define VEILCAST_H
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
// 48 kHz mono in, interleaved stereo effects only. Count in low byte, ready bit 0x100.
void *vc_echo_new(uint64_t seed);
// Test harness only: schedule a calibrated click without a simultaneous input.
bool vc_echo_play(void *state);
void vc_echo_free(void *state);
uint32_t vc_echo(void *state, const float *mono, float *stereo, uint32_t frames, float amount);
// Interleaved normalized Float32 PCM. Use one shared time origin and seed for A/V.
void vc_audio(float *samples, uint32_t frames, uint32_t channels, uint32_t sample_rate, double seconds, uint64_t seed, float strength);
// Top-left BGRA. 12 floats: two iris (x,y,rx,ry) then two shoulder (x,y) in pixels.
// Mutable fresh marks plus two eyelid center x,y,width,height boxes in pixels.
void vc_gaze(uint8_t *bgra, uint32_t width, uint32_t height, uint32_t stride, double seconds, uint64_t seed, float *marks, const float *lids, float strength, float elevation);
float vc_call_elevation(float elevation, float restored);
void *vc_call_eyes_new(void);
void vc_call_eyes_free(void *state);
void vc_call_eyes_reset(void *state);
float vc_call_eyes(void *state, uint8_t *bgra, uint32_t width, uint32_t height, uint32_t stride, double seconds, float *marks, float *lids, float strength);
// pose[5]: nose x, y and face width (px), yaw and pitch (radians).
float vc_call_eyes_pose(void *state, uint8_t *bgra, uint32_t width, uint32_t height, uint32_t stride, double seconds, float *marks, float *lids, float strength, const float *pose);
// Person confidence 0..255, click_age in seconds or -1 for independent movement.
void vc_shoulders_masked(uint8_t *bgra,uint32_t width,uint32_t height,uint32_t stride,double seconds,uint64_t seed,const float *marks,float amount,const uint8_t *mask,uint32_t mw,uint32_t mh,uint32_t mstride,double click_age);
// mode 0 off, 1 camera with glances, 2 camera, 3 video call, 4 reading.
void vc_gaze_mode(uint8_t *bgra, uint32_t width, uint32_t height, uint32_t stride, double seconds, uint64_t seed, float *marks, const float *lids, float strength, float elevation, uint32_t mode);
double vc_first_glance(uint64_t seed);
void vc_video(uint8_t *bgra, uint32_t width, uint32_t height, uint32_t stride, double seconds, uint64_t seed, const float *marks, float eyes, float shoulders);
// Packed top-left alpha text mask. Null or empty means reflections without letters.
void vc_video_text(uint8_t *bgra, uint32_t width, uint32_t height, uint32_t stride, double seconds, uint64_t seed, const float *marks, float eyes, float shoulders, const uint8_t *alpha, uint32_t text_width, uint32_t text_height);
// 22 floats in top-left pixels, image-left first. Eye boxes (cx,cy,w,h) x2,
// brow centers (x,y) x2, lip corners (x,y) x2, lip center (x,y), inner lip
// height, inner brow distance, yaw and pitch in radians. Zero for missing brows.
void vc_expression(uint8_t *bgra, uint32_t width, uint32_t height, uint32_t stride, const float *features, float amount);
// 12 floats in/out. Input eye sizes are full eyelid widths and heights. Zero means missing.
void vc_track(float *state, const float *detections, float seconds_since_last_measurement);
// Person confidence mask: top-left origin, one byte per pixel, with row stride.
// Face is normalized x,y,width,height. Output is normalized x,y on image right then left;
// the return bits 1 and 2 indicate measured points. Missing points are zero.
uint32_t vc_shoulder_contour(const uint8_t *mask, uint32_t width, uint32_t height, uint32_t stride, const float *face, float *out);
void vc_fixture(uint8_t *bgra, uint32_t width, uint32_t height, uint32_t stride, float *marks);
void vc_bus_clear(void);
void vc_bus_write(uint64_t first, uint32_t frames, const float *stereo);
void vc_bus_read(uint64_t first, uint32_t frames, float *stereo);
#ifdef __cplusplus
}
#endif
#endif
