// sctest: 尝试用 NDK 公开的 ASurfaceControl API 建一个纯色 layer
#include <stdio.h>
#include <unistd.h>
#include <android/surface_control.h>
#include <android/native_window.h>
#include <android/data_space.h>

int main(void) {
  printf("STEP begin\n"); fflush(stdout);
  ASurfaceControl* sc = ASurfaceControl_create(NULL, "dsh-winshow");
  printf("ASurfaceControl_create(NULL) = %p\n", (void*)sc); fflush(stdout);
  if (sc == NULL) { printf("CREATE_NULL\n"); return 1; }

  ASurfaceTransaction* tx = ASurfaceTransaction_create();
  printf("TX = %p\n", (void*)tx); fflush(stdout);
  if (tx == NULL) { ASurfaceControl_release(sc); return 2; }

  ASurfaceTransaction_setVisibility(tx, sc, ASURFACE_TRANSACTION_VISIBILITY_SHOW);
  ASurfaceTransaction_setZOrder(tx, sc, 100000);
  ARect src = {0, 0, 320, 240};
  ARect dst = {0, 0, 320, 240};
  ASurfaceTransaction_setGeometry(tx, sc, &src, &dst, 0);
  ASurfaceTransaction_setColor(tx, sc, 0.2f, 0.4f, 0.8f, 1.0f,
                               ADATASPACE_UNKNOWN);
  printf("SETUP done, applying\n"); fflush(stdout);
  ASurfaceTransaction_apply(tx);
  printf("APPLIED\n"); fflush(stdout);
  sleep(6);
  printf("HOLD_END\n");
  ASurfaceTransaction_delete(tx);
  ASurfaceControl_release(sc);
  printf("SCTEST_DONE\n");
  return 0;
}
