import AppKit
import AVFoundation
import ScreenCaptureKit

/// Capture a fixed rectangle of the display filtered to the actual PiP
/// window only. The compositing background is opaque to exclude other apps.
final class Sink: NSObject, SCStreamOutput, SCStreamDelegate {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adapter: AVAssetWriterInputPixelBufferAdaptor
    var first: CMTime?
    var timecodes: [Double] = []
    let queue = DispatchQueue(label:"preview.movie",qos:.userInteractive)
    init(_ output: URL, width: Int, height: Int) throws {
        writer = try AVAssetWriter(outputURL:output,fileType:.mp4)
        input = AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:width,AVVideoHeightKey:height,
            AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey: 9_000_000,AVVideoExpectedSourceFrameRateKey:60,
                AVVideoMaxKeyFrameIntervalKey:60,AVVideoAllowFrameReorderingKey:false]])
        input.expectsMediaDataInRealTime=true
        adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:nil)
        writer.add(input)
        super.init()
    }
    func stream(_ stream:SCStream,didOutputSampleBuffer sample:CMSampleBuffer,of type:SCStreamOutputType) {
        guard type == .screen, sample.isValid, let image=sample.imageBuffer, input.isReadyForMoreMediaData else {return}
        let t=sample.presentationTimeStamp
        if first == nil {first=t;writer.startSession(atSourceTime:.zero)}
        let point=CMTimeSubtract(t,first!)
        if adapter.append(image,withPresentationTime:point){timecodes.append(point.seconds)}
    }
    func stream(_ stream:SCStream,didStopWithError error:Error){print(error.localizedDescription)}
}
@main enum Recorder {
    static func main() async throws {
        let args=CommandLine.arguments
        let output=URL(fileURLWithPath:args[1])
        let region=CGRect(x:Int(args[2])!,y:Int(args[3])!,width:Int(args[4])!,height:Int(args[5])!)
        let stop=URL(fileURLWithPath:args[6])
        let content=try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        guard let window=content.windows.first(where: { $0.owningApplication?.bundleIdentifier=="com.zhangcheng.AgentCUA"
                    && $0.windowLayer==3 && $0.title=="Computer Use" }),
              let display=content.displays.first(where:{$0.frame.contains(window.frame)}) else {print("No panel");exit(2)}
        let filter=SCContentFilter(display:display,including:[window])
        let cfg=SCStreamConfiguration()
        cfg.width=Int(region.width)*2;cfg.height=Int(region.height)*2;cfg.sourceRect=region
        cfg.showsCursor=false;cfg.capturesAudio=false;cfg.queueDepth=6
        cfg.minimumFrameInterval=CMTime(value:1,timescale:60)
        cfg.pixelFormat=kCVPixelFormatType_32BGRA
        let matte=CGColor(red:0.105,green:0.105,blue:0.115,alpha:1)
        cfg.backgroundColor=matte
        defer { withExtendedLifetime(matte) {} }
        let sink=try Sink(output,width:cfg.width,height:cfg.height)
        let stream=SCStream(filter:filter,configuration:cfg,delegate:sink)
        try stream.addStreamOutput(sink,type:.screen,sampleHandlerQueue:sink.queue)
        guard sink.writer.startWriting() else {print(sink.writer.error as Any);exit(2)}
        try await stream.startCapture()
        try Data("ready".utf8).write(to:output.appendingPathExtension("ready"))
        for _ in 0..<300 {
            try await Task.sleep(nanoseconds:100_000_000)
            if FileManager.default.fileExists(atPath:stop.path) { break }
        }
        try await stream.stopCapture()
        sink.queue.sync { sink.input.markAsFinished() }
        await sink.writer.finishWriting()
        print("Captured",sink.timecodes.count,"frames over",sink.timecodes.last ?? 0,"seconds",sink.writer.error as Any)
        guard sink.writer.status == .completed else {exit(3)}
        try JSONSerialization.data(withJSONObject:sink.timecodes).write(to:output.appendingPathExtension("json"))
    }
}
