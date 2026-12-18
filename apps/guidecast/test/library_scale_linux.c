// Minimal test-only GTK 3 embedder. Use the runtime ABI so the benchmark
// can also run on Flutter SDK images without the GTK development package.
#include <stdlib.h>

extern void gtk_init(int *, char ***);
extern void *gtk_window_new(int);
extern void gtk_window_set_default_size(void *, int, int);
extern void gtk_container_add(void *, void *);
extern void gtk_widget_show_all(void *);
extern void gtk_widget_grab_focus(void *);
extern void gtk_main(void);
extern void *fl_dart_project_new(void);
extern void *fl_view_new(void *);

int main(int argc, char **argv) {
  const char *layout = getenv("BENCH_TV");
  const int tv = layout && *layout == '1';
  gtk_init(&argc, &argv);
  void *window = gtk_window_new(0);
  gtk_window_set_default_size(window, tv ? 1280 : 1024, tv ? 720 : 768);
  void *view = fl_view_new(fl_dart_project_new());
  gtk_container_add(window, view);
  gtk_widget_show_all(window);
  gtk_widget_grab_focus(view);
  gtk_main();
  return 1;
}
