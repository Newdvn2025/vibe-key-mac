#include <assert.h>
#include <math.h>
#include <stdio.h>
#include "VibeKeyAudio.c"

static UInt32 device_uint(AudioObjectPropertySelector selector,AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress address={selector,scope,kAudioObjectPropertyElementMain};
    UInt32 value=999,size=0;
    assert(NullAudio_GetDevicePropertyData(gAudioServerPlugInDriverRef,kObjectID_Device,0,&address,0,NULL,sizeof(value),&size,&value)==noErr);
    assert(size==sizeof(value));return value;
}
int main(void) {
    AudioObjectPropertyAddress address={kAudioObjectPropertyName,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    CFStringRef value=NULL;UInt32 size=0;
    assert(NullAudio_GetDevicePropertyData(gAudioServerPlugInDriverRef,kObjectID_Device,0,&address,0,NULL,sizeof(value),&size,&value)==noErr);
    assert(CFEqual(value,CFSTR("Vibe Key 麦克风")));
    address.mSelector=kAudioDevicePropertyDeviceUID;
    assert(NullAudio_GetDevicePropertyData(gAudioServerPlugInDriverRef,kObjectID_Device,0,&address,0,NULL,sizeof(value),&size,&value)==noErr);
    assert(CFEqual(value,CFSTR("cn.aigchong.vibekey.microphone")));
    assert(device_uint(kAudioDevicePropertyDeviceCanBeDefaultDevice,kAudioObjectPropertyScopeInput)==1);
    assert(device_uint(kAudioDevicePropertyDeviceCanBeDefaultDevice,kAudioObjectPropertyScopeOutput)==0);
    assert(device_uint(kAudioDevicePropertyDeviceCanBeDefaultSystemDevice,kAudioObjectPropertyScopeOutput)==0);
    assert(device_uint(kAudioDevicePropertyLatency,kAudioObjectPropertyScopeInput)==512);
    assert(NullAudio_StartIO(gAudioServerPlugInDriverRef,kObjectID_Device,1)==noErr);
    float source[256],dest[256];
    for(unsigned i=0;i<128;i++){source[i*2]=sinf(i*0.1f)*0.2f;source[i*2+1]=-source[i*2];}
    AudioServerPlugInIOCycleInfo cycle={0};cycle.mOutputTime.mSampleTime=4096;
    assert(NullAudio_DoIOOperation(gAudioServerPlugInDriverRef,kObjectID_Device,kObjectID_Stream_Output,1,kAudioServerPlugInIOOperationWriteMix,128,&cycle,source,NULL)==noErr);
    cycle.mInputTime.mSampleTime=4096+512;
    assert(NullAudio_DoIOOperation(gAudioServerPlugInDriverRef,kObjectID_Device,kObjectID_Stream_Input,2,kAudioServerPlugInIOOperationReadInput,128,&cycle,dest,NULL)==noErr);
    for(unsigned i=0;i<256;i++)assert(fabsf(dest[i]-source[i])<0.00001f);
    atomic_store(&gMute_Input_Master_Value,true);
    assert(NullAudio_DoIOOperation(gAudioServerPlugInDriverRef,kObjectID_Device,kObjectID_Stream_Input,2,kAudioServerPlugInIOOperationReadInput,128,&cycle,dest,NULL)==noErr);
    for(unsigned i=0;i<256;i++)assert(dest[i]==0);
    atomic_store(&gMute_Input_Master_Value,false);
    cycle.mInputTime.mSampleTime=4096+512+VK_RING_FRAMES;
    assert(NullAudio_DoIOOperation(gAudioServerPlugInDriverRef,kObjectID_Device,kObjectID_Stream_Input,2,kAudioServerPlugInIOOperationReadInput,128,&cycle,dest,NULL)==noErr);
    for(unsigned i=0;i<256;i++)assert(dest[i]==0); // stopped writer cannot replay stale samples
    assert(NullAudio_StopIO(gAudioServerPlugInDriverRef,kObjectID_Device,1)==noErr);
    assert(NullAudio_StartIO(gAudioServerPlugInDriverRef,kObjectID_Device,1)==noErr);
    cycle.mInputTime.mSampleTime=4096+512;
    assert(NullAudio_DoIOOperation(gAudioServerPlugInDriverRef,kObjectID_Device,kObjectID_Stream_Input,2,kAudioServerPlugInIOOperationReadInput,128,&cycle,dest,NULL)==noErr);
    for(unsigned i=0;i<256;i++)assert(dest[i]==0);
    cycle.mInputTime.mSampleTime=-1024;
    assert(NullAudio_DoIOOperation(gAudioServerPlugInDriverRef,kObjectID_Device,kObjectID_Stream_Input,2,kAudioServerPlugInIOOperationReadInput,128,&cycle,dest,NULL)==noErr);
    for(unsigned i=0;i<256;i++)assert(dest[i]==0);
    puts("HAL driver name/UID, default-output isolation, audio loopback, 512-frame delay, mute and stale/reset silence: PASS");
}
