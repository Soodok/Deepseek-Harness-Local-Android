/* gpubench —— GPU 纯渲染吞吐（不含 PNG 写盘），R204/R205 基线 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <dlfcn.h>
#include <time.h>

typedef void *EGLDisplay, *EGLSurface, *EGLContext, *EGLConfig;
typedef int EGLint; typedef unsigned int EGLBoolean;
#define EGL_NO_DISPLAY ((EGLDisplay)0)
#define EGL_NO_CONTEXT ((EGLContext)0)
#define EGL_NO_SURFACE ((EGLSurface)0)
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

int main(int argc, char**argv){
    int W = (argc>1)?atoi(argv[1]):320;
    int H = (argc>2)?atoi(argv[2]):240;
    int N = (argc>3)?atoi(argv[3]):120;

    void*hegl=dlopen("/system/lib64/libEGL.so",RTLD_NOW);
    void*hgl=dlopen("/system/lib64/libGLESv2.so",RTLD_NOW);
    if(!hegl||!hgl){printf("dlopen_fail\n");return 1;}

    EGLDisplay(*pGD)(void*)=dlsym(hegl,"eglGetDisplay");
    EGLBoolean(*pIni)(EGLDisplay,EGLint*,EGLint*)=dlsym(hegl,"eglInitialize");
    EGLBoolean(*pCh)(EGLDisplay,const EGLint*,EGLConfig*,EGLint,EGLint*)=dlsym(hegl,"eglChooseConfig");
    EGLSurface(*pPS)(EGLDisplay,EGLConfig,const EGLint*)=dlsym(hegl,"eglCreatePbufferSurface");
    EGLContext(*pCC)(EGLDisplay,EGLConfig,EGLContext,const EGLint*)=dlsym(hegl,"eglCreateContext");
    EGLBoolean(*pMC)(EGLDisplay,EGLSurface,EGLSurface,EGLContext)=dlsym(hegl,"eglMakeCurrent");
    EGLBoolean(*pSwap)(EGLDisplay,EGLSurface)=dlsym(hegl,"eglSwapBuffers");

    int64_t t_init0=now_ns();
    EGLDisplay d=pGD((void*)0);
    if(!pIni(d,NULL,NULL)){printf("init_fail\n");return 1;}
    const EGLint ca[]={EGL_SURFACE_TYPE,EGL_PBUFFER_BIT,EGL_RENDERABLE_TYPE,EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE,8,EGL_GREEN_SIZE,8,EGL_BLUE_SIZE,8,EGL_ALPHA_SIZE,8,EGL_NONE};
    EGLConfig cfg=NULL; EGLint nc=0;
    if(!pCh(d,ca,&cfg,1,&nc)||nc<1){printf("no_config\n");return 1;}
    const EGLint pb[]={EGL_WIDTH,W,EGL_HEIGHT,H,EGL_NONE};
    EGLSurface s=pPS(d,cfg,pb);
    const EGLint cattr[]={EGL_CONTEXT_CLIENT_VERSION,2,EGL_NONE};
    EGLContext c=pCC(d,cfg,EGL_NO_CONTEXT,cattr);
    if(!pMC(d,s,s,c)){printf("make_current_fail\n");return 1;}
    int64_t t_init1=now_ns();

    void(*pVP)(int,int,int,int)=dlsym(hgl,"glViewport");
    void(*pCCf)(float,float,float,float)=dlsym(hgl,"glClearColor");
    void(*pClr)(unsigned)=dlsym(hgl,"glClear");
    void(*pFin)(void)=dlsym(hgl,"glFinish");
    void(*pEn)(unsigned)=dlsym(hgl,"glEnable");
    void(*pDis)(unsigned)=dlsym(hgl,"glDisable");
    void(*pSci)(int,int,int,int)=dlsym(hgl,"glScissor");

    const unsigned char*(*pGS)(unsigned)=dlsym(hgl,"glGetString");
    printf("renderer=%s\n", pGS?(const char*)pGS(0x1F01):"?");
    printf("resolution=%dx%d frames=%d\n", W,H,N);

    pVP(0,0,W,H);
    int64_t t0=now_ns();
    for(int i=0;i<N;i++){
        /* 每帧三色带，颜色随帧变化，确保真的在画 */
        pCCf((float)((i*7)%256)/255.0f, 0.10f, 0.30f, 1.0f);
        pClr(0x4000);
        pEn(0x0C11);
        for(int k=0;k<3;k++){
            pSci(0, k*H/3, W, H/3);
            if(k==0) pCCf((float)((i*3)%256)/255.0f,0.20f,0.25f,1.0f);
            else if(k==1) pCCf(0.20f,(float)((i*5)%256)/255.0f,0.35f,1.0f);
            else pCCf(0.20f,0.45f,(float)((i*11)%256)/255.0f,1.0f);
            pClr(0x4000);
        }
        pDis(0x0C11);
        if(pFin) pFin();
    }
    int64_t t1=now_ns();

    long long total_us=(t1-t0)/1000;
    double per_ms=(double)total_us/1000.0/N;
    double fps=1000000.0/((double)total_us/N);
    printf("init_us=%lld\n",(long long)((t_init1-t_init0)/1000));
    printf("render_total_us=%lld per_frame_ms=%.3f fps=%.1f\n",(long long)total_us,per_ms,fps);

    /* 一次 glReadPixels 抽样验证 GPU 真的画了 */
    uint8_t*px=malloc(W*H*4);
    void(*pRP)(int,int,int,int,unsigned,unsigned,void*)=dlsym(hgl,"glReadPixels");
    pRP(0,0,W,H,0x1908,0x1401,px);
    printf("rgba sample=%d,%d,%d,%d\n",px[0],px[1],px[2],px[3]);
    printf("GPUBENCH_DONE\n");
    free(px);
    return 0;
}
