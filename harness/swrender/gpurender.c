/* gpurender —— EGL pbuffer + GLES 真 GPU 渲染 + glReadPixels 回读 + 落 PNG（R190/R191/R198/R199 的可行路径）
 *
 * 全程不需要 SurfaceFlinger / gralloc / WMS：
 *   EGL surfaceless pbuffer → GLES 画 → glReadPixels 回 CPU → 自写 PNG
 */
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

#define W 320
#define H 240

static uint32_t crc_table[256];
static void crc_init(void){for(uint32_t n=0;n<256;n++){uint32_t c=n;for(int k=0;k<8;k++)c=(c&1)?0xEDB88320u^(c>>1):(c>>1);crc_table[n]=c;}}
static uint32_t crc32_calc(const uint8_t*b,size_t l){uint32_t c=0xFFFFFFFFu;for(size_t i=0;i<l;i++)c=crc_table[(c^b[i])&0xFF]^(c>>8);return c^0xFFFFFFFFu;}
static uint32_t adler32_calc(const uint8_t*b,size_t l){uint32_t a=1,x=0;for(size_t i=0;i<l;i++){a=(a+b[i])%65521;x=(x+a)%65521;}return (x<<16)|a;}
static void put32(uint8_t*p,uint32_t v){p[0]=v>>24;p[1]=v>>16;p[2]=v>>8;p[3]=v;}
static void chunk(FILE*f,const char*t,const uint8_t*d,uint32_t l){
    uint8_t h[8]; put32(h,l); memcpy(h+4,t,4); fwrite(h,1,8,f);
    if(l) fwrite(d,1,l,f);
    uint8_t*cat=malloc(4+l); memcpy(cat,t,4); if(l)memcpy(cat+4,d,l);
    uint32_t c=crc32_calc(cat,4+l); free(cat);
    uint8_t cb[4]; put32(cb,c); fwrite(cb,1,4,f);
}
static int write_png_rgb(const char*path,const uint8_t*rgb,int w,int h){
    size_t stride=1+w*3, total=stride*h;
    uint8_t*raw=malloc(total);
    for(int y=0;y<h;y++){raw[(size_t)y*stride]=0; memcpy(raw+(size_t)y*stride+1, rgb+(size_t)y*w*3, w*3);}
    FILE*f=fopen(path,"wb"); if(!f){free(raw);return -1;}
    static const uint8_t sig[8]={0x89,'P','N','G',0x0D,0x0A,0x1A,0x0A};
    fwrite(sig,1,8,f);
    uint8_t ih[13]; put32(ih,w); put32(ih+4,h); ih[8]=8; ih[9]=2; ih[10]=0; ih[11]=0; ih[12]=0;
    chunk(f,"IHDR",ih,13);
    size_t zc=total+(total/65535+1)*5+16; uint8_t*z=malloc(zc); size_t zn=0;
    z[zn++]=0x78; z[zn++]=0x01; size_t off=0;
    while(off<total){size_t c=total-off; if(c>65535)c=65535; int fin=(off+c>=total);
        z[zn++]=(uint8_t)(fin?1:0); z[zn++]=(uint8_t)(c&0xFF); z[zn++]=(uint8_t)((c>>8)&0xFF);
        z[zn++]=(uint8_t)((c^0xFFFF)&0xFF); z[zn++]=(uint8_t)(((c^0xFFFF)>>8)&0xFF);
        memcpy(z+zn,raw+off,c); zn+=c; off+=c;}
    uint32_t ad=adler32_calc(raw,total); put32(z+zn,ad); zn+=4;
    chunk(f,"IDAT",z,(uint32_t)zn); chunk(f,"IEND",NULL,0);
    fclose(f); free(z); free(raw); return 0;
}

int main(int argc, char**argv){
    const char*out = (argc>1)?argv[1]:"gpu.png";
    crc_init();
    struct timespec t0,t1; clock_gettime(CLOCK_MONOTONIC,&t0);

    void*hegl=dlopen("/system/lib64/libEGL.so",RTLD_NOW);
    void*hgl=dlopen("/system/lib64/libGLESv2.so",RTLD_NOW);
    if(!hegl||!hgl){printf("dlopen_fail egl=%p gl=%p\n",hegl,hgl);return 1;}

    #define SYM(h,n) dlsym(h,n)
    EGLDisplay(*pGetDisplay)(void*)=SYM(hegl,"eglGetDisplay");
    EGLBoolean(*pInit)(EGLDisplay,EGLint*,EGLint*)=SYM(hegl,"eglInitialize");
    EGLBoolean(*pChoose)(EGLDisplay,const EGLint*,EGLConfig*,EGLint,EGLint*)=SYM(hegl,"eglChooseConfig");
    EGLSurface(*pCPS)(EGLDisplay,EGLConfig,const EGLint*)=SYM(hegl,"eglCreatePbufferSurface");
    EGLContext(*pCC)(EGLDisplay,EGLConfig,EGLContext,const EGLint*)=SYM(hegl,"eglCreateContext");
    EGLBoolean(*pMC)(EGLDisplay,EGLSurface,EGLSurface,EGLContext)=SYM(hegl,"eglMakeCurrent");
    EGLBoolean(*pT)(EGLDisplay)=SYM(hegl,"eglTerminate");

    EGLDisplay d=pGetDisplay((void*)0);
    if(!pInit(d,NULL,NULL)){printf("init_fail\n");return 1;}

    const EGLint ca[]={EGL_SURFACE_TYPE,EGL_PBUFFER_BIT,EGL_RENDERABLE_TYPE,EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE,8,EGL_GREEN_SIZE,8,EGL_BLUE_SIZE,8,EGL_ALPHA_SIZE,8,EGL_NONE};
    EGLConfig cfg=NULL; EGLint nc=0;
    if(!pChoose(d,ca,&cfg,1,&nc)||nc<1){printf("no_config\n");return 1;}

    const EGLint pb[]={EGL_WIDTH,W,EGL_HEIGHT,H,EGL_NONE};
    EGLSurface s=pCPS(d,cfg,pb);
    const EGLint cattr[]={EGL_CONTEXT_CLIENT_VERSION,2,EGL_NONE};
    EGLContext c=pCC(d,cfg,EGL_NO_CONTEXT,cattr);
    if(!pMC(d,s,s,c)){printf("make_current_fail\n");return 1;}

    void(*pViewport)(int,int,int,int)=SYM(hgl,"glViewport");
    void(*pClearColor)(float,float,float,float)=SYM(hgl,"glClearColor");
    void(*pClear)(unsigned)=SYM(hgl,"glClear");
    void(*pReadPixels)(int,int,int,int,unsigned,unsigned,void*)=SYM(hgl,"glReadPixels");
    const unsigned char*(*pGetString)(unsigned)=SYM(hgl,"glGetString");
    void(*pFinish)(void)=SYM(hgl,"glFinish");

    char*ca2[]={(char*)"glColorMask",(char*)"glScissor"}; (void)ca2;
    void(*pClearColor_fn)(float,float,float,float)=pClearColor;

    printf("renderer=%s\n", pGetString?(const char*)pGetString(0x1F01):"?");
    printf("gl_version=%s\n", pGetString?(const char*)pGetString(0x1F02):"?");

    /* 画：清成紫红，视口全屏，再用 glClear 分段画三色带 */
    pViewport(0,0,W,H);
    pClearColor_fn(0.15f,0.10f,0.30f,1.0f);
    pClear(0x4000);
    /* 用 scissor 洗出三条色带 */
    void(*pEnable)(unsigned)=SYM(hgl,"glEnable");
    void(*pScissor)(int,int,int,int)=SYM(hgl,"glScissor");
    pEnable(0x0C11); /* GL_SCISSOR_TEST */
    for(int i=0;i<3;i++){
        pScissor(0, i*H/3, W, H/3);
        if(i==0) pClearColor_fn(0.90f,0.20f,0.25f,1.0f);
        else if(i==1) pClearColor_fn(0.20f,0.80f,0.35f,1.0f);
        else pClearColor_fn(0.20f,0.45f,0.95f,1.0f);
        pClear(0x4000);
    }
    void(*pDisable)(unsigned)=SYM(hgl,"glDisable");
    pDisable(0x0C11);
    if(pFinish) pFinish();

    uint8_t*px=malloc(W*H*4);
    pReadPixels(0,0,W,H,0x1908 /*GL_RGBA*/,0x1401 /*GL_UNSIGNED_BYTE*/,px);

    /* 转 RGB 并统计（GL 原点在左下，需翻转行） */
    uint8_t*rgb=malloc(W*H*3);
    int uniq_r=0, uniq_g=0, uniq_b=0;
    for(int y=0;y<H;y++){
        int sy=H-1-y;
        for(int x=0;x<W;x++){
            size_t si=((size_t)sy*W+x)*4, di=((size_t)y*W+x)*3;
            rgb[di]=px[si]; rgb[di+1]=px[si+1]; rgb[di+2]=px[si+2];
        }
    }
    /* 三带中心像素 */
    #define PX(x,y) printf("px(%d,%d)=(%d,%d,%d)\n",x,y,rgb[((size_t)(y)*W+(x))*3],rgb[((size_t)(y)*W+(x))*3+1],rgb[((size_t)(y)*W+(x))*3+2])
    PX(W/2, H/6); PX(W/2, H/2); PX(W/2, 5*H/6);
    #undef PX

    int rc=write_png_rgb(out,rgb,W,H);
    clock_gettime(CLOCK_MONOTONIC,&t1);
    long long us=(long long)(t1.tv_sec-t0.tv_sec)*1000000LL+(t1.tv_nsec-t0.tv_nsec)/1000LL;
    printf("size=%dx%d png_rc=%d total_us=%lld path=%s\n",W,H,rc,us,out);
    printf("GPURENDER_DONE\n");
    pT(d);
    free(px); free(rgb);
    return rc==0?0:1;
}
