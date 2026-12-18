import AVFoundation
import CoreVideo
import Foundation
// Synthetic, account-free fixtures for PlayerViewportNativeTests.
// swift Native/ViewportSmoke/generate-fixtures.swift /tmp/okvideo-viewport-fixtures
// Set OKVIDEO_VIEWPORT_FIXTURES to that directory in the test environment.
guard CommandLine.arguments.count == 2 else {
    fatalError("Pass an output directory for synthetic display fixtures")
}
let root = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
for (name,w,h,sar,rotate) in [("wide",640,360,1.0,false),("classic",480,360,1.0,false),("cinema",720,300,1.0,false),("portrait",360,640,1.0,false),("sar",720,576,16.0/15,false),("rotated",640,360,1.0,true)] {
 let url=root.appendingPathComponent(name+".mp4")
 if FileManager.default.fileExists(atPath:url.path) { try FileManager.default.removeItem(at:url) }
 let writer=try AVAssetWriter(outputURL:url,fileType:.mp4)
 var settings:[String:Any]=[AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:w,AVVideoHeightKey:h]
 if sar != 1 { settings[AVVideoPixelAspectRatioKey]=[AVVideoPixelAspectRatioHorizontalSpacingKey:16,AVVideoPixelAspectRatioVerticalSpacingKey:15] }
 let input=AVAssetWriterInput(mediaType:.video,outputSettings:settings)
 if rotate { input.transform=CGAffineTransform(rotationAngle:.pi/2) }
 let adaptor=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,kCVPixelBufferWidthKey as String:w,kCVPixelBufferHeightKey as String:h])
 writer.add(input);writer.startWriting();writer.startSession(atSourceTime:.zero)
 var pixel:CVPixelBuffer?
 CVPixelBufferCreate(kCFAllocatorDefault,w,h,kCVPixelFormatType_32BGRA,nil,&pixel)
 let buffer=pixel!;CVPixelBufferLockBaseAddress(buffer,[])
 let bytes=CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to:UInt8.self),stride=CVPixelBufferGetBytesPerRow(buffer)
 let radius=min(Double(w)*sar,Double(h))*0.085
 for y in 0..<h { for x in 0..<w {
  let dx=(Double(x)-Double(w)/2)*sar,dy=Double(y)-Double(h)/2
  let white=dx*dx+dy*dy<radius*radius
  let i=y*stride+x*4
  bytes[i]=white ? 255:140;bytes[i+1]=white ? 255:80;bytes[i+2]=white ? 255:35;bytes[i+3]=255
 }}
 CVPixelBufferUnlockBaseAddress(buffer,[])
 for frame in 0..<90 { while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval:0.002) }; if !adaptor.append(buffer,withPresentationTime:CMTime(value:Int64(frame),timescale:30)){fatalError("append failed: \(String(describing:writer.error))")}}
 input.markAsFinished();let done=DispatchSemaphore(value:0);writer.finishWriting{done.signal()};done.wait()
 guard writer.status == .completed else {fatalError("\(String(describing:writer.error))")}
 print(name)
}
