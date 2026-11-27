/**
 * @file SharedMemoryCameraProvider.cpp
 *
 * This file implements a module that provides camera images from a simulator that writes them into a POSIX shared
 * memory segment, as NUSim does for its head camera.
 */

#include "SharedMemoryCameraProvider.h"
#include "ImageProcessing/ColorModelConversions.h"
#include "Platform/SystemCall.h"
#include "Platform/Time.h"
#include "Streaming/InStreams.h"
#include <cmath>
#include <cstring>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

MAKE_MODULE(SharedMemoryCameraProvider);

thread_local SharedMemoryCameraProvider* SharedMemoryCameraProvider::theInstance = nullptr;

SharedMemoryCameraProvider::SharedMemoryCameraProvider()
{
  theInstance = this;

  InMapFile stream("cameraIntrinsics.cfg");
  if(stream.exists())
    stream >> cameraIntrinsics;
  cameraInfo.width = 544;
  cameraInfo.height = 448;
  updateCameraInfo();

  reader.start(this, &SharedMemoryCameraProvider::read);
}

SharedMemoryCameraProvider::~SharedMemoryCameraProvider()
{
  reader.stop();
  theInstance = nullptr;
}

void SharedMemoryCameraProvider::updateCameraInfo()
{
  cameraInfo.openingAngleWidth = cameraIntrinsics.openingAngleWidth;
  cameraInfo.openingAngleHeight = cameraIntrinsics.openingAngleHeight;
  cameraInfo.opticalCenter = {cameraIntrinsics.opticalCenter.x() * cameraInfo.width,
                              cameraIntrinsics.opticalCenter.y() * cameraInfo.height};
  cameraInfo.updateFocalLength();
}

void SharedMemoryCameraProvider::read()
{
  Thread::nameCurrentThread("SharedMemoryCamera");
  const Header* header = nullptr;
  size_t mappedSize = 0;
  uint64_t lastSeq = 0;
  std::vector<unsigned char> frame;
  while(reader.isRunning())
  {
    if(!header)
    {
      const int fd = shm_open(("/" + segment).c_str(), O_RDONLY, 0);
      struct stat info;
      if(fd >= 0 && !fstat(fd, &info) && static_cast<size_t>(info.st_size) > sizeof(Header))
      {
        void* address = mmap(nullptr, info.st_size, PROT_READ, MAP_SHARED, fd, 0);
        if(address != MAP_FAILED)
        {
          header = static_cast<const Header*>(address);
          mappedSize = info.st_size;
        }
      }
      if(fd >= 0)
        close(fd);
      if(!header || header->magic != Header::magicValue || header->version != 2)
      {
        if(header)
          munmap(const_cast<Header*>(header), mappedSize);
        header = nullptr;
        Thread::sleep(500);
        continue;
      }
    }

    // A frame is complete when the seqlock is even, and unchanged across the copy.
    const uint64_t before = __atomic_load_n(&header->seqlock, __ATOMIC_ACQUIRE);
    if(before == lastSeq || (before & 1) || sizeof(Header) + header->dataSize > mappedSize)
    {
      Thread::sleep(2);
      continue;
    }
    frame.resize(header->dataSize);
    std::memcpy(frame.data(), header + 1, frame.size());
    const int frameWidth = static_cast<int>(header->width);
    const int frameHeight = static_cast<int>(header->height);
    const float frameFov = header->fov;
    if(__atomic_load_n(&header->seqlock, __ATOMIC_ACQUIRE) != before)
      continue;
    lastSeq = before;

    SYNC;
    rgb.swap(frame);
    width = frameWidth;
    height = frameHeight;
    fov = frameFov;
    lastImageTimestamp = Time::getCurrentSystemTime();
    imageSignal.post();
  }
  if(header)
    munmap(const_cast<Header*>(header), mappedSize);
}

void SharedMemoryCameraProvider::update(CameraImage& theCameraImage)
{
  SYNC;
  if(width != cameraInfo.width || height != cameraInfo.height || (fov > 0.f && fov != cameraIntrinsics.openingAngleWidth))
  {
    if(width && height)
    {
      cameraInfo.width = width;
      cameraInfo.height = height;
    }
    if(fov > 0.f)
    {
      // The simulator renders a pinhole camera: one focal length for both directions.
      cameraIntrinsics.openingAngleWidth = fov;
      cameraIntrinsics.openingAngleHeight = 2.f * std::atan(std::tan(fov / 2.f) * cameraInfo.height / cameraInfo.width);
      cameraIntrinsics.opticalCenter = {0.5f, 0.5f};
    }
    updateCameraInfo();
  }
  theCameraImage.setResolution(cameraInfo.width / 2, cameraInfo.height);

  // No frame yet, or one that doesn't fill the image
  if(rgb.empty() || width != cameraInfo.width || height != cameraInfo.height
     || rgb.size() != static_cast<size_t>(width * height * 3))
    return;

  // Two rgb8 pixels make one YUYV pixel: their own Y, and U and V averaged.
  const unsigned char* src = rgb.data();
  for(int y = 0; y < cameraInfo.height; ++y)
    for(PixelTypes::YUYVPixel* p = theCameraImage[y], * pEnd = p + theCameraImage.width; p < pEnd; ++p, src += 6)
    {
      unsigned char u0, v0, u1, v1;
      ColorModelConversions::fromRGBToYUV(src[0], src[1], src[2], p->y0, u0, v0);
      ColorModelConversions::fromRGBToYUV(src[3], src[4], src[5], p->y1, u1, v1);
      p->u = static_cast<unsigned char>((u0 + u1) / 2);
      p->v = static_cast<unsigned char>((v0 + v1) / 2);
    }

  theCameraImage.timestamp = lastImageTimestamp;
  theJPEGImageRequest.startCompression();
}

bool SharedMemoryCameraProvider::isFrameDataComplete()
{
  if(theInstance)
    return theInstance->theCameraImage.timestamp != theInstance->lastImageTimestamp;
  else
    return true;
}

void SharedMemoryCameraProvider::waitForFrameData()
{
  if(theInstance)
  {
    const bool noImageYet = !theInstance->theCameraImage.timestamp;
    const bool success = theInstance->imageSignal.wait(noImageYet ? theInstance->maxWaitForImage : theInstance->minWaitForImage);
    if(success && noImageYet)
      SystemCall::say("Camera ready");
    while(success && theInstance->imageSignal.tryWait());
  }
}
