/* eglprobe —— 探 EGL surfaceless（不依赖 SurfaceFlinger 的 GPU 路径，R190/R191）
 *
 * 关键问题：App 域能不能 dlopen 系统 libEGL.so 并拿到 surfaceless display？
 * 如果行，M6 就有一条真 GPU 路径（哪怕没有 WMS/SurfaceFlinger）。
 */
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <dlfcn.h>

typedef void *EGLDisplay;
typedef void *EGLSurface;
typedef void *EGLContext;
typedef void *EGLConfig;
typedef int EGLint;
typedef unsigned int EGLBoolean;
typedef unsigned int EGLenum;

#define EGL_DEFAULT_DISPLAY ((void*)0)
#define EGL_NO_CONTEXT ((EGLContext)0)
#define EGL_NO_DISPLAY ((EGLDisplay)0)
#define EGL_NO_SURFACE ((EGLSurface)0)
#define EGL_SURFACE_TYPE 0x3033
#define EGL_PBUFFER_BIT 0x0001
#define EGL_RENDERABLE_TYPE 0x3040
#define EGL_OPENGL_ES2_BIT 0x0004
#define EGL_RED_SIZE 0x3024
#define EGL_GREEN_SIZE 0x3023
#define EGL_BLUE_SIZE 0x3022
#define EGL_ALPHA_SIZE 0x3021
#define EGL_DEPTH_SIZE 0x3025
#define EGL_NONE 0x3038
#define EGL_WIDTH 0x3057
#define EGL_HEIGHT 0x3056
#define EGL_EXTENSIONS 0x3055
#define EGL_VENDOR 0x3053
#define EGL_VERSION 0x3054

int main(void) {
    const char *libs[] = {
        "/system/lib64/libEGL.so",
        "libEGL.so",
        "/system/lib64/libGLESv2.so",
        "libGLESv2.so",
    };
    void *hegl = NULL, *hgles = NULL;
    for (size_t i = 0; i < 4; i++) {
        void *h = dlopen(libs[i], RTLD_NOW);
        if (h) {
            printf("DLOPEN ok %s\n", libs[i]);
            if (strstr(libs[i], "libEGL") && !hegl) hegl = h;
            if (strstr(libs[i], "GLESv2") && !hgles) hgles = h;
        } else {
            printf("DLOPEN fail %s : %s\n", libs[i], dlerror());
        }
    }
    if (!hegl) { printf("no_libegl\nEGLPROBE_DONE\n"); return 1; }

    EGLDisplay (*eglGetDisplay)(void*) = dlsym(hegl, "eglGetDisplay");
    const char* (*eglQueryString)(EGLDisplay, EGLint) = dlsym(hegl, "eglQueryString");
    EGLBoolean (*eglInitialize)(EGLDisplay, EGLint*, EGLint*) = dlsym(hegl, "eglInitialize");
    EGLBoolean (*eglChooseConfig)(EGLDisplay, const EGLint*, EGLConfig*, EGLint, EGLint*) = dlsym(hegl, "eglChooseConfig");
    EGLSurface (*eglCreatePbufferSurface)(EGLDisplay, EGLConfig, const EGLint*) = dlsym(hegl, "eglCreatePbufferSurface");
    EGLContext (*eglCreateContext)(EGLDisplay, EGLConfig, EGLContext, const EGLint*) = dlsym(hegl, "eglCreateContext");
    EGLBoolean (*eglMakeCurrent)(EGLDisplay, EGLSurface, EGLSurface, EGLContext) = dlsym(hegl, "eglMakeCurrent");
    EGLBoolean (*eglTerminate)(EGLDisplay) = dlsym(hegl, "eglTerminate");

    if (!eglGetDisplay || !eglInitialize) { printf("no_symbols\nEGLPROBE_DONE\n"); return 1; }

    EGLDisplay d = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    printf("eglGetDisplay=%p\n", d);
    if (d == EGL_NO_DISPLAY) { printf("no_display\nEGLPROBE_DONE\n"); return 1; }

    int maj = 0, min = 0;
    EGLBoolean ini = eglInitialize(d, &maj, &min);
    printf("eglInitialize=%d version=%d.%d\n", (int)ini, maj, min);
    if (!ini) { printf("init_failed\nEGLPROBE_DONE\n"); return 1; }

    printf("EGL_VENDOR=%s\n", eglQueryString ? eglQueryString(d, EGL_VENDOR) : "(null)");
    printf("EGL_VERSION=%s\n", eglQueryString ? eglQueryString(d, EGL_VERSION) : "(null)");
    const char *ext = eglQueryString ? eglQueryString(d, EGL_EXTENSIONS) : NULL;
    printf("EGL_EXTENSIONS=%.120s\n", ext ? ext : "(null)");
    if (ext) printf("HAS_surfaceless=%d\n", strstr(ext, "surfaceless") || strstr(ext, "device_base") ? 1 : 0);

    const EGLint cfgattr[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    EGLConfig cfg = NULL;
    EGLint ncfg = 0;
    EGLBoolean ch = eglChooseConfig(d, cfgattr, &cfg, 1, &ncfg);
    printf("eglChooseConfig=%d n=%d cfg=%p\n", (int)ch, (int)ncfg, cfg);

    if (ncfg > 0 && eglCreatePbufferSurface) {
        const EGLint pb[] = { EGL_WIDTH, 64, EGL_HEIGHT, 64, EGL_NONE };
        EGLSurface s = eglCreatePbufferSurface(d, cfg, pb);
        printf("pbuffer_surface=%p\n", s);
        if (s != EGL_NO_SURFACE && eglCreateContext && eglMakeCurrent) {
            const EGLint ctxattr[] = { 0x3098 /*EGL_CONTEXT_CLIENT_VERSION*/, 2, EGL_NONE };
            EGLContext c = eglCreateContext(d, cfg, EGL_NO_CONTEXT, ctxattr);
            printf("context=%p\n", c);
            if (c != EGL_NO_CONTEXT) {
                EGLBoolean mc = eglMakeCurrent(d, s, s, c);
                printf("eglMakeCurrent=%d\n", (int)mc);
                if (mc) {
                    if (hgles) {
                        void (*glGetString_fn)(unsigned int) = NULL;
                        const unsigned char* (*pglGetString)(unsigned int) = dlsym(hgles, "glGetString");
                        if (pglGetString) {
                            printf("GL_VENDOR=%s\n", (const char*)pglGetString(0x1F00));
                            printf("GL_RENDERER=%s\n", (const char*)pglGetString(0x1F01));
                            printf("GL_VERSION=%s\n", (const char*)pglGetString(0x1F02));
                        }
                        (void)glGetString_fn;
                    }
                    /* 真画一次：清屏为绿色 */
                    void (*glViewport)(int,int,int,int) = hgles ? dlsym(hgles,"glViewport") : NULL;
                    void (*glClearColor)(float,float,float,float) = hgles ? dlsym(hgles,"glClearColor") : NULL;
                    void (*glClear)(unsigned int) = hgles ? dlsym(hgles,"glClear") : NULL;
                    if (glViewport && glClearColor && glClear) {
                        glViewport(0,0,64,64);
                        glClearColor(0.0f, 1.0f, 0.0f, 1.0f);
                        glClear(0x00004000); /* GL_COLOR_BUFFER_BIT */
                        printf("GL_CLEAR_ISSUED=1\n");
                    } else {
                        printf("GL_FUNCS_MISSING vp=%p cc=%p cl=%p\n", glViewport, glClearColor, glClear);
                    }
                }
            }
        }
    }

    if (eglTerminate) eglTerminate(d);
    printf("EGLPROBE_DONE\n");
    return 0;
}
