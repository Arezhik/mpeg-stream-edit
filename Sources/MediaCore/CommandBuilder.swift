import Foundation

public enum ExportPreset: Sendable {
    case losslessTrim
    case losslessJoin
    case demux
    case videotoolboxTranscode(deinterlace: Bool)
}

public struct CommandBuilder {
    public static func build(
        timeline: ProjectTimeline,
        preset: ExportPreset,
        outputPath: String,
        concatListPath: String? = nil
    ) -> [String] {
        var args: [String] = []
        
        if timeline.fixTimecodeBreaks {
            args += ["-fflags", "+genpts+igndts", "-err_detect", "ignore_err"]
        }
        
        switch preset {
        case .losslessTrim:
            guard let seg = timeline.segments.first else { return args }
            args += ["-ss", "\(seg.inPoint)", "-to", "\(seg.outPoint)", "-i", seg.sourceURL.path]
            args += ["-map", "0:v:0", "-c", "copy"]
            if timeline.fixTimecodeBreaks {
                args += ["-avoid_negative_ts", "make_zero"]
            }
            args += [outputPath]
            
        case .losslessJoin:
            guard let list = concatListPath else { return args }
            args += ["-f", "concat", "-safe", "0", "-i", list, "-c", "copy", outputPath]
            
        case .demux:
            guard let url = timeline.segments.first?.sourceURL else { return args }
            args += ["-i", url.path]
            args += ["-map", "0:v:0", "-c:v", "copy", "video.mp4"]
            args += ["-map", "0:a:0", "-c:a", "copy", "audio.m4a"]
            
        case .videotoolboxTranscode(let deinterlace):
            guard let url = timeline.segments.first?.sourceURL else { return args }
            args += ["-i", url.path, "-c:v", "hevc_videotoolbox", "-q:v", "65", "-c:a", "aac", "-b:a", "256k"]
            if deinterlace {
                args += ["-vf", "yadif=1"]
            }
            args += [outputPath]
        }
        
        return args
    }
    
    public static func concatListContent(for segments: [EditSegment]) -> String {
        segments.map { seg in
            "file '\(seg.sourceURL.path)'\ninpoint \(seg.inPoint)\noutpoint \(seg.outPoint)\n"
        }.joined()
    }
}
