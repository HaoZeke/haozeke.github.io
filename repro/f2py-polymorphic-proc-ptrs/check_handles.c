#include <math.h>
#include <stdio.h>
#include "handles.h"

int main(void)
{
    handle c = new_circle(5.0);
    handle b = new_rectangle(3.0, 4.0);
    double x, y;
    int failed = measure(c, &x) || measure(b, &y);
    if (!failed) {
        printf("circle %.6f, rectangle %.6f\n", x, y);
        failed = !(fabs(x - 78.53981633974483) < 1e-12 && y == 12.0);
    }
    release(&b);
    release(&c);
    if (c.ptr || b.ptr || !measure(c, &x)) return 1;
    return failed;
}
