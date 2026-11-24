#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef struct O { int a; struct O* prev; } O;
static int fib(int n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
static int add3(int x) { return x + 3; }
int main(int argc, char** argv) {
    const char* b = argv[1]; volatile int lim;
    if (!strcmp(b, "fib")) printf("%d\n", fib(32));
    else if (!strcmp(b, "loop")) { lim = 100000000; int s = 0; for (int i = 0; i < lim; i++) s += 3; printf("%d\n", s); }
    else if (!strcmp(b, "dbl")) { lim = 50000000; double x = 1.0; for (int i = 0; i < lim; i++) x = x * 0.999999 + 0.5; printf("%.14g\n", x); }
    else if (!strcmp(b, "field")) { lim = 50000000; volatile struct { int x; } o = { 0 }; for (int i = 0; i < lim; i++) o.x = o.x + 1; printf("%d\n", o.x); }
    else if (!strcmp(b, "inline")) { lim = 100000000; int s = 0; for (int i = 0; i < lim; i++) s = add3(s); printf("%d\n", s); }
    else if (!strcmp(b, "alloc")) { lim = 10000000; O* last = NULL; for (int i = 0; i < lim; i++) { O* o = malloc(sizeof(O)); o->a = i; o->prev = last; free(last); last = o; o->prev = NULL; } printf("%d\n", last->a); }
    return 0;
}
