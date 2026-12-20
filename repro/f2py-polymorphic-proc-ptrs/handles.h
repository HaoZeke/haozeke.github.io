#ifndef GEOMETRY_HANDLES_H
#define GEOMETRY_HANDLES_H

/* Each constructor gives the caller one owning handle. */
typedef struct {
    void *ptr;
    int tag;
} handle;

handle new_circle(double radius);
handle new_rectangle(double width, double height);
int measure(handle h, double *area);
void release(handle *h);

#endif
