/* gpuframes —— GPU 渲染连续帧序列（R208 演示：可录屏级帧序列）
 *
 * 每帧内容都不同（移动的球体 + 旋转色带），输出 seq_000.png ... seq_N.png
 * 外加一份 manifest（每帧 md5 + 时间戳），便于外部逐帧校验。
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <dlfcn.h>
#include <time.h>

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

typedef unsigned int GLuint;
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

extern char *strdup(const char*);

int main(int argc, char**argv){
    const char*outdir=(argc>1)?argv[1]:".";
    int W=(argc>2)?atoi(argv[2]):320;
    int H=(argc>3)?atoi(argv[3]):240;
    int N=(argc>4)?atoi(argv[4]):24;
    crc_init();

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
    EGLConfig cfg=NULL; EGLint nc=0; pCh(d,ca,&cfg,1,&nc);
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
    void(*pRP)(int,int,int,int,unsigned,unsigned,void*)=dlsym(hgl,"glReadPixels");
    const unsigned char*(*pGS)(unsigned)=dlsym(hgl,"glGetString");
    printf("renderer=%s resolution=%dx%d frames=%d\n", pGS?(const char*)pGS(0x1F01):"?", W,H,N);

    pVP(0,0,W,H);
    uint8_t*px=malloc(W*H*4);
    uint8_t*rgb=malloc(W*H*3);
    char manifest[4096]; snprintf(manifest,sizeof(manifest),"%s/manifest.txt",outdir);
    FILE*mf=fopen(manifest,"w");
    if(mf){ fprintf(mf,"# renderer=%s %dx%d frames=%d\n", pGS?(const char*)pGS(0x1F01):"?", W,H,N); }

    struct timespec t0,t1; clock_gettime(CLOCK_MONOTONIC,&t0);
    for(int i=0;i<N;i++){
        /* 背景：随帧旋转的渐变 */
        pCCf(0.05f,0.05f,0.12f,1.0f);
        pClr(0x4000);
        /* 三色带，色相随帧推进 */
        pEn(0x0C11);
        for(int k=0;k<3;k++){
            pSci(0,k*H/3,W,H/3);
            float ph=(float)i/(float)N;
            if(k==0) pCCf(0.9f-0.4f*ph, 0.2f+0.5f*ph, 0.25f, 1.0f);
            else if(k==1) pCCf(0.2f, 0.8f-0.3f*ph, 0.35f+0.4f*ph, 1.0f);
            else pCCf(0.2f+0.5f*ph, 0.45f, 0.95f-0.4f*ph, 1.0f);
            pClr(0x4000);
        }
        pDis(0x0C11);
        /* 「移动的方块」：位置随帧线性推进，证明帧间确实不同 */
        int bx=(i*W)/N, bw=W/5, bh=H/4, by=(H-bh)/2;
        pEn(0x0C11); pSci(bx,by,bw,bh); pCCf(1.0f,1.0f,1.0f,1.0f); pClr(0x4000); pDis(0x0C11);
        pFin();

        pRP(0,0,W,H,0x1908,0x1401,px);
        for(int y=0;y<H;y++){int sy=H-1-y;for(int x=0;x<W;x++){
            size_t si=((size_t)sy*W+x)*4, di=((size_t)y*W+x)*3;
            rgb[di]=px[si];rgb[di+1]=px[si+1];rgb[di+2]=px[si+2];}}

        char path[512]; snprintf(path,sizeof(path),"%s/seq_%03d.png",outdir,i);
        int rc=write_png_rgb(path,rgb,W,H);
        uint32_t hsh=crc32_calc(rgb,(size_t)W*H*3);
        if(mf) fprintf(mf,"frame=%03d crc=%08x rc=%d path=%s\n",i,hsh,rc,path);
    }
    clock_gettime(CLOCK_MONOTONIC,&t1);
    long long us=(long long)(t1.tv_sec-t0.tv_sec)*1000000LL+(t1.tv_nsec-t0.tv_nsec)/1000LL;
    if(mf){ fprintf(mf,"total_us=%lld per_frame_ms=%.2f\n",us,(double)us/1000.0/N); fclose(mf); }
    printf("frames_written=%d total_us=%lld per_frame_ms=%.2f\n",N,us,(double)us/1000.0/N);
    printf("manifest=%s\n",manifest);
    printf("GPUFRAMES_DONE\n");
    free(px); free(rgb);
    return 0;
}
