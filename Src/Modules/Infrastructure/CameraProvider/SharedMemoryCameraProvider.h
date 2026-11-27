/**
 * @file SharedMemoryCameraProvider.h
 *
 * This file declares a module that provides camera images from a simulator that writes them into a POSIX shared
 * memory segment, as NUSim does for its head camera. It stands in for the X5CameraProvider in simulation.
 */

#pragma once

#include "Framework/Module.h"
#include "Platform/Semaphore.h"
#include "Platform/Thread.h"
#include "Representations/Configuration/CameraIntrinsics.h"
#include "Representations/Infrastructure/CameraImage.h"
#include "Representations/Infrastructure/CameraInfo.h"
#include "Representations/Infrastructure/FrameInfo.h"
#include "Representations/Infrastructure/JPEGImageRequest.h"
#include <cstdint>
#include <vector>

MODULE(SharedMemoryCameraProvider,
{,
  REQUIRES(CameraImage),
  PROVIDES_WITHOUT_MODIFY(CameraImage),
  PROVIDES(CameraInfo),
  PROVIDES(CameraIntrinsics),
  PROVIDES(FrameInfo),
  USES(JPEGImageRequest),
  LOADS_PARAMETERS(
  {,
    (std::string) segment, /**< The shared memory segment the simulator writes the images into. */
    (int) maxWaitForImage, /**< Timeout in ms for waiting for new images after the camera was just set up. */
    (int) minWaitForImage, /**< Timeout in ms for waiting for new images when the camera was previously working. */
  }),
});

class SharedMemoryCameraProvider : public SharedMemoryCameraProviderBase
{
  /** The segment's header, followed by width * height rgb8 pixels. Matches NUSim's SharedImageHeader (version 2). */
  struct Header
  {
    static constexpr uint32_t magicValue = 0x4E42494D; // "NBIM"
    uint32_t magic;
    uint32_t version;
    uint64_t seqlock; /**< Odd while the simulator writes a frame, even once it is complete. */
    uint32_t dataSize;
    uint32_t width;
    uint32_t height;
    char encoding[32];
    float focalLength;
    float fov; /**< Horizontal opening angle in radians. */
    float centreX;
    float centreY;
    float k1;
    float k2;
  };

  DECLARE_SYNC;
  thread_local static SharedMemoryCameraProvider* theInstance; /**< The only instance in this thread, if any. */
  Semaphore imageSignal; /**< Announces a new image to waitForFrameData(). */
  CameraInfo cameraInfo; /**< The intrinsic calibration of the camera. */
  CameraIntrinsics cameraIntrinsics; /**< The intrinsic calibration of the camera. */
  Thread reader; /**< Copies each new frame out of the segment. */
  std::vector<unsigned char> rgb; /**< The latest frame. */
  int width = 0; /**< The latest frame's width in pixels. */
  int height = 0; /**< The latest frame's height in pixels. */
  float fov = 0.f; /**< The latest frame's horizontal opening angle. */
  unsigned lastImageTimestamp = 0; /**< When the latest frame arrived. */

  void update(CameraImage& theCameraImage) override;
  void update(CameraInfo& theCameraInfo) override {theCameraInfo = cameraInfo;}
  void update(CameraIntrinsics& theCameraIntrinsics) override {theCameraIntrinsics = cameraIntrinsics;}
  void update(FrameInfo& theFrameInfo) override {theFrameInfo.time = theCameraImage.timestamp;}

  /** Maps the segment, once it exists, and copies every complete frame out of it. */
  void read();

  /** Sets the camera info from the camera intrinsics. */
  void updateCameraInfo();

public:
  SharedMemoryCameraProvider();
  ~SharedMemoryCameraProvider();

  /**
   * The method returns whether a new image is available.
   * @return Is an new image available?
   */
  static bool isFrameDataComplete();

  /** The method waits for a new image. */
  static void waitForFrameData();
};
