/* SPDX-License-Identifier: GPL-3.0-or-later */
/* How long does it take to get a frame out of the TV's GPU? Compares the ways
 * WebKit's shared-memory render target could use: glReadPixels() into client
 * memory (BGRA and RGBA, renderbuffer and texture, whole frame and parts of
 * it) and glReadPixels() into a pixel buffer object that is mapped afterwards.
 * Prints wall time and CPU time per frame. */
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifndef GL_BGRA_EXT
#define GL_BGRA_EXT 0x80E1
#endif
enum { W = 1280, H = 720, N = 12 };

static double ms(clockid_t c) {
    struct timespec t;
    clock_gettime(c, &t);
    return t.tv_sec * 1000.0 + t.tv_nsec / 1e6;
}
static uint8_t *px;
static void draw(int i) {
    glDisable(GL_SCISSOR_TEST);
    glClearColor(0, 0, (i % 10) / 10.0f, 0.5f);
    glClear(GL_COLOR_BUFFER_BIT);
    glEnable(GL_SCISSOR_TEST);
    glScissor(100 + i, 300, 60, 60);
    glClearColor(0, 1, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    glDisable(GL_SCISSOR_TEST);
}
static void client(const char *name, int w, int h, GLenum fmt) {
    double r = 0, c = 0, g = 0;
    for (int i = 0; i < N; i++) {
        draw(i);
        double a = ms(CLOCK_MONOTONIC);
        glFinish();
        double b = ms(CLOCK_MONOTONIC), cb = ms(CLOCK_THREAD_CPUTIME_ID);
        glReadPixels(0, 0, w, h, fmt, GL_UNSIGNED_BYTE, px);
        g += b - a;
        r += ms(CLOCK_MONOTONIC) - b;
        c += ms(CLOCK_THREAD_CPUTIME_ID) - cb;
    }
    printf("%-34s draw %5.1f  read %6.1f ms  cpu %6.1f ms  err 0x%x\n", name, g / N, r / N, c / N, glGetError());
}
static void pbo(const char *name, int w, int h, GLenum fmt, GLenum usage) {
    GLuint b[2];
    size_t n = (size_t) w * h * 4;
    glGenBuffers(2, b);
    for (int i = 0; i < 2; i++) {
        glBindBuffer(GL_PIXEL_PACK_BUFFER, b[i]);
        glBufferData(GL_PIXEL_PACK_BUFFER, n, NULL, usage);
    }
    double tr = 0, tf = 0, tm = 0, tc = 0, cpu = 0;
    int bad = 0;
    for (int i = 0; i < N; i++) {
        draw(i);
        glFinish();
        double c0 = ms(CLOCK_THREAD_CPUTIME_ID), t0 = ms(CLOCK_MONOTONIC);
        glBindBuffer(GL_PIXEL_PACK_BUFFER, b[i & 1]);
        glReadPixels(0, 0, w, h, fmt, GL_UNSIGNED_BYTE, NULL);
        GLsync s = glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
        double t1 = ms(CLOCK_MONOTONIC);
        glClientWaitSync(s, GL_SYNC_FLUSH_COMMANDS_BIT, 1000000000ull);
        glDeleteSync(s);
        double t2 = ms(CLOCK_MONOTONIC);
        void *p = glMapBufferRange(GL_PIXEL_PACK_BUFFER, 0, n, GL_MAP_READ_BIT);
        double t3 = ms(CLOCK_MONOTONIC);
        if (p) memcpy(px, p, n);
        else bad++;
        glUnmapBuffer(GL_PIXEL_PACK_BUFFER);
        double t4 = ms(CLOCK_MONOTONIC);
        tr += t1 - t0, tf += t2 - t1, tm += t3 - t2, tc += t4 - t3, cpu += ms(CLOCK_THREAD_CPUTIME_ID) - c0;
    }
    const uint8_t *q = px + ((size_t) 310 * w + 130) * 4;
    printf("%-34s read %.1f + wait %.1f + map %.1f + copy %.1f = %6.1f ms  cpu %5.1f ms  err 0x%x bad %d px %d,%d,%d,%d\n", name,
           tr / N, tf / N, tm / N, tc / N, (tr + tf + tm + tc) / N, cpu / N, glGetError(), bad, w > 200 && h > 400 ? q[0] : 0,
           w > 200 && h > 400 ? q[1] : 0, w > 200 && h > 400 ? q[2] : 0, w > 200 && h > 400 ? q[3] : 0);
    glBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
    glDeleteBuffers(2, b);
}
int main(void) {
    EGLDisplay d = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (!eglInitialize(d, NULL, NULL)) return printf("no EGL 0x%x\n", eglGetError()), 1;
    eglBindAPI(EGL_OPENGL_ES_API);
    EGLint ca[] = {EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT, EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE};
    EGLConfig cfg;
    EGLint n = 0;
    eglChooseConfig(d, ca, &cfg, 1, &n);
    EGLint xa[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
    EGLContext c = eglCreateContext(d, cfg, EGL_NO_CONTEXT, xa);
    if (!c || !eglMakeCurrent(d, EGL_NO_SURFACE, EGL_NO_SURFACE, c)) return printf("no context 0x%x\n", eglGetError()), 1;
    printf("%s / %s\n", glGetString(GL_RENDERER), glGetString(GL_VERSION));
    px = malloc((size_t) W * H * 4);
    memset(px, 1, (size_t) W * H * 4);
    double t = ms(CLOCK_MONOTONIC);
    uint8_t *cp = malloc((size_t) W * H * 4);
    for (int i = 0; i < N; i++) memcpy(cp, px, (size_t) W * H * 4);
    printf("memcpy of a frame in normal memory: %.1f ms\n", (ms(CLOCK_MONOTONIC) - t) / N);
    for (int tex = 0; tex < 2; tex++) {
        GLuint fbo, rb;
        glGenFramebuffers(1, &fbo);
        glBindFramebuffer(GL_FRAMEBUFFER, fbo);
        if (tex) {
            glGenTextures(1, &rb);
            glBindTexture(GL_TEXTURE_2D, rb);
            glTexStorage2D(GL_TEXTURE_2D, 1, GL_RGBA8, W, H);
            glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, rb, 0);
        } else {
            glGenRenderbuffers(1, &rb);
            glBindRenderbuffer(GL_RENDERBUFFER, rb);
            glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, W, H);
            glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, rb);
        }
        printf("-- %s (status 0x%x)\n", tex ? "texture" : "renderbuffer", glCheckFramebufferStatus(GL_FRAMEBUFFER));
        client("client BGRA 1280x720", W, H, GL_BGRA_EXT);
        client("client RGBA 1280x720", W, H, GL_RGBA);
        client("client BGRA 1280x180", W, 180, GL_BGRA_EXT);
        client("client BGRA 400x300", 400, 300, GL_BGRA_EXT);
        pbo("PBO BGRA STREAM_READ 1280x720", W, H, GL_BGRA_EXT, GL_STREAM_READ);
        pbo("PBO RGBA STREAM_READ 1280x720", W, H, GL_RGBA, GL_STREAM_READ);
        pbo("PBO RGBA DYNAMIC_READ 1280x720", W, H, GL_RGBA, GL_DYNAMIC_READ);
        pbo("PBO RGBA STREAM_READ 400x300", 400, 300, GL_RGBA, GL_STREAM_READ);
    }
    return 0;
}
