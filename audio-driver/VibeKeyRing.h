#pragma once
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

#define VK_RING_FRAMES 16384u
#define VK_INPUT_DELAY 512u
typedef struct { _Atomic uint64_t stamp, stereo; } VKFrame;
typedef struct { VKFrame frames[VK_RING_FRAMES]; } VKRing;
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "Audio callbacks require lock-free 64-bit atomics");

static inline void vk_ring_reset(VKRing *ring) {
    for (unsigned i=0;i<VK_RING_FRAMES;i++) atomic_store(&ring->frames[i].stamp,UINT64_MAX);
}
// AudioServer calls one mixed-output writer; readers may run concurrently.
// Timestamp tags prevent a stopped writer or ring wrap from replaying old audio.
static inline void vk_ring_write(VKRing *ring,uint64_t time,const float *samples,unsigned count,float gain) {
    for(unsigned i=0;i<count;i++) {
        VKFrame *f=&ring->frames[(time+i)%VK_RING_FRAMES];
        float stereo[2]={samples[i*2]*gain,samples[i*2+1]*gain};uint64_t bits;
        memcpy(&bits,stereo,sizeof(bits));
        atomic_store_explicit(&f->stamp,UINT64_MAX,memory_order_seq_cst);
        atomic_store_explicit(&f->stereo,bits,memory_order_seq_cst);
        atomic_store_explicit(&f->stamp,time+i,memory_order_seq_cst);
    }
}
static inline void vk_ring_read(VKRing *ring,uint64_t time,float *samples,unsigned count,float gain) {
    for(unsigned i=0;i<count;i++) {
        uint64_t t=time+i;float stereo[2]={0,0};
        if(t>=VK_INPUT_DELAY) {
            t-=VK_INPUT_DELAY;VKFrame *f=&ring->frames[t%VK_RING_FRAMES];
            uint64_t before=atomic_load_explicit(&f->stamp,memory_order_seq_cst);
            uint64_t bits=atomic_load_explicit(&f->stereo,memory_order_seq_cst);
            uint64_t after=atomic_load_explicit(&f->stamp,memory_order_seq_cst);
            if(before==t&&after==t)memcpy(stereo,&bits,sizeof(bits));
        }
        samples[i*2]=stereo[0]*gain;samples[i*2+1]=stereo[1]*gain;
    }
}
