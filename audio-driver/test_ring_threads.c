#include <assert.h>
#include <stdbool.h>
#include <pthread.h>
#include <stdio.h>
#include "VibeKeyRing.h"
static VKRing ring;
static _Atomic uint64_t latest;
static _Atomic bool finished;
static void *writer(void *unused) {
    (void)unused;
    for(uint64_t time=1;time<200000;time++) {
        float value=(float)(time%1023+1),samples[2]={value,-value};
        vk_ring_write(&ring,time,samples,1,1);
        atomic_store(&latest,time);
    }
    atomic_store(&finished,true);return NULL;
}
int main(void) {
    vk_ring_reset(&ring);pthread_t thread;assert(pthread_create(&thread,NULL,writer,NULL)==0);
    do {
        uint64_t t=atomic_load(&latest);float samples[2];
        vk_ring_read(&ring,t+VK_INPUT_DELAY,samples,1,1);
        assert(samples[0]+samples[1]==0);
        assert(samples[0]==0||samples[0]==(float)(t%1023+1));
    } while(!atomic_load(&finished));
    pthread_join(thread,NULL);
    float samples[2];vk_ring_read(&ring,UINT64_C(1000000),samples,1,1);assert(samples[0]==0&&samples[1]==0);
    puts("Concurrent ring-buffer integrity and no stale replay: PASS");
}
