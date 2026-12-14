/* gpuloop —— 长时间 GPU 渲染循环，测稳定性（R206）
 *
 * 每 30 秒打一条心跳（帧数/耗时/RSS），跑够指定秒数。
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <dlfcn.h>
#include <time.h>
#include <unistd.h>

typedef void *EGLDisplay, *EGLSurface, *EGLContext, *EGLConfig;
typedef int EGLint; typedef unsigned int EGLBoolean;
#define EGL_NO_CONTEXT ((EGLContext)0)
#define EGL_SURFACE_TYPE 0x3033
#define EGL_PBUFFER_BIT 0x0001
#define EGL_RENDERABLE_TYPE 0x3040
#define EGL_OPENGL_ES2_BIT 0x0004
#define EGL_RED_SIZE 0x3024
#define EGL_GREEN_SIZE 0x3023
#define EGL_BLUE_SIZE 0x3022
#define EGL_ALPHA_SIZE 0x3021
#define EGL_NONE 0x3038
#define EGL_WIDTH 0x3057
#define EGL_HEIGHT 0x3056
#define EGL_CONTEXT_CLIENT_VERSION 0x3098

static int64_t now_ns(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return (int64_t)t.tv_sec*1000000000LL+t.tv_nsec;}
static long rss_kb(void){
    FILE*f=fopen("/proc/self/statm","r"); if(!f) return -1;
    long a=0,b=0; fscanf(f,"%ld %ld",&a,&b); fclose(f);
    return b*(long)(sysconf(_SC_PAGESIZE)/1024);
}

int main(int argc, char**argv){
    int dur = (argc>1)?atoi(argv[1]):300;
    int W = (argc>2)?atoi(argv[2]):640;
    int H = (argc>3)?atoi(argv[3]):480;

    void*hegl=dlopen("/system/lib64/libEGL.so",RTLD_NOW);
    void*hgl=dlopen("/system/lib64/libGLESv2.so",RTLD_NOW);
    EGLDisplay(*pGD)(void*)=dlsym(hegl,"eglGetDisplay");
    EGLBoolean(*pIni)(EGLDisplay,EGLint*,EGLint*)=dlsym(hegl,"eglInitialize");
    EGLBoolean(*pCh)(EGLDisplay,const EGLint*,EGLConfig*,EGLint,EGLint*)=dlsym(hegl,"eglChooseConfig");
    EGLSurface(*pPS)(EGLDisplay,EGLConfig,const EGLint*)=dlsym(hegl,"eglCreatePbufferSurface");
    EGLContext(*pCC)(EGLDisplay,EGLConfig,EGLContext,const EGLint*)=dlsym(hegl,"eglCreateContext");
    EGLBoolean(*pMC)(EGLDisplay,EGLSurface,EGLSurface,EGLContext)=dlsym(hegl,"eglMakeCurrent");

    EGLDisplay d=pGD((void*)0);
    if(!pIni(d,NULL,NULL)){printf("init_fail\n");return 1;}
    const EGLint ca[]={EGL_SURFACE_TYPE,EGL_PBUFFER_BIT,EGL_RENDERABLE_TYPE,EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE,8,EGL_GREEN_SIZE,8,EGL_BLUE_SIZE,8,EGL_ALPHA_SIZE,8,EGL_NONE};
    EGLConfig cfg=NULL; EGLint nc=0;
    pCh(d,ca,&cfg,1,&nc);
    const EGLint pb[]={EGL_WIDTH,W,EGL_HEIGHT,H,EGL_NONE};
    EGLSurface s=pPS(d,cfg,pb);
    const EGLint cattr[]={EGL_CONTEXT_CLIENT_VERSION,2,EGL_NONE};
    EGLContext c=pCC(d,cfg,EGL_NO_CONTEXT,cattr);
    if(!pMC(d,s,s,c)){printf("make_current_fail\n");return 1;}

    void(*pVP)(int,int,int,int)=dlsym(hgl,"glViewport");
    void(*pCCf)(float,float,float,float)=dlsym(hgl,"glClearColor");
    void(*pClr)(unsigned)=dlsym(hgl,"glClear");
    void(*pFin)(void)=dlsym(hgl,"glFinish");
    void(*pEn)(unsigned)=dlsym(hgl,"glEnable");
    void(*pDis)(unsigned)=dlsym(hgl,"glDisable");
    void(*pSci)(int,int,int,int)=dlsym(hgl,"glScissor");

    const unsigned char*(*pGS)(unsigned)=dlsym(hgl,"glGetString");
    printf("renderer=%s resolution=%dx%d duration=%ds\n", pGS?(const char*)pGS(0x1F01):"?", W,H,dur);
    fflush(stdout);

    pVP(0,0,W,H);
    int64_t t0=now_ns();
    long frames=0, errors=0;
    int64_t next_beat = t0 + 30000000000LL;   /* 30s */
    int64_t last_beat = t0;
    long frames_at_beat = 0;

    while(1){
        int64_t t=now_ns();
        if(t-t0 >= (int64_t)dur*1000000000LL) break;
        pCCf((float)((frames*7)%256)/255.0f,0.10f,0.30f,1.0f);
        pClr(0x4000);
        pEn(0x0C11);
        for(int k=0;k<3;k++){
            pSci(0,k*H/3,W,H/3);
            if(k==0) pCCf((float)((frames*3)%256)/255.0f,0.20f,0.25f,1.0f);
            else if(k==1) pCCf(0.20f,(float)((frames*5)%256)/255.0f,0.35f,1.0f);
            else pCCf(0.20f,0.45f,(float)((frames*11)%256)/255.0f,1.0f);
            pClr(0x4000);
        }
        pDis(0x0C11);
        pFin();
        frames++;
        if(t >= next_beat){
            long dq = frames - frames_at_beat;
            int64_t dt = t - last_beat;
            double fps = dq * 1000000000.0 / (double)dt;
            printf("SOAK elapsed=%llds frames=%ld fps=%.1f rss=%ldKB err=%ld\n",
                   (long long)((t-t0)/1000000000LL), frames, fps, rss_kb(), errors);
            fflush(stdout);
            frames_at_beat = frames; last_beat = t; next_beat += 30000000000LL;
        }
    }
    int64_t t1=now_ns();
    double avg = frames * 1e9 / (double)(t1-t0);
    printf("SOAK_FINAL seconds=%lld frames=%ld avg_fps=%.1f rss=%ldKB errors=%ld\n",
           (long long)((t1-t0)/1000000000LL), frames, avg, rss_kb(), errors);
    printf("GPULOOP_DONE\n");
    return 0;
}
