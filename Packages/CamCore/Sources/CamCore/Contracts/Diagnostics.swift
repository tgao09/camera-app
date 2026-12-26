import Foundation

/// One camera format, in the shape the report file uses.
public struct FormatRecord: Codable, Hashable, Sendable {
    public var lens: Lens
    public var width: Int
    public var height: Int
    public var pixelFormat: String      // four characters, "x422"
    public var minFPS: Double
    public var maxFPS: Double
    public var colorSpaces: [String]
    public var isoMin: Double
    public var isoMax: Double
    public var apertureMin: Double
    public var apertureMax: Double
    public var apertureStops: [Double]
    public var shutterMin: Double
    public var shutterMax: Double
    public var binned: Bool
    public var photoSizes: [String]     // "8064x6048"
    public var zoomBeforeUpscale: Double
    public var stabilization: [String]
    public init(lens: Lens, width: Int, height: Int, pixelFormat: String, minFPS: Double, maxFPS: Double,
                colorSpaces: [String], isoMin: Double, isoMax: Double, apertureMin: Double, apertureMax: Double,
                apertureStops: [Double], shutterMin: Double, shutterMax: Double, binned: Bool,
                photoSizes: [String], zoomBeforeUpscale: Double, stabilization: [String]) {
        self.lens = lens
        self.width = width
        self.height = height
        self.pixelFormat = pixelFormat
        self.minFPS = minFPS
        self.maxFPS = maxFPS
        self.colorSpaces = colorSpaces
        self.isoMin = isoMin
        self.isoMax = isoMax
        self.apertureMin = apertureMin
        self.apertureMax = apertureMax
        self.apertureStops = apertureStops
        self.shutterMin = shutterMin
        self.shutterMax = shutterMax
        self.binned = binned
        self.photoSizes = photoSizes
        self.zoomBeforeUpscale = zoomBeforeUpscale
        self.stabilization = stabilization
    }
}

/// Facts about the running session that only the camera actor can read.
public struct CameraDiagnostics: Codable, Hashable, Sendable {
    public var layout: String
    public var hardwareCost: Double
    public var videoCodecs: [String]        // offered by the recording output
    public var outputPixelFormats: [String]
    public var droppedFrames: Int           // since the layout was applied
    public var framesCarryExif: Bool
    public var formats: [FormatRecord]
    public init(layout: String, hardwareCost: Double, videoCodecs: [String], outputPixelFormats: [String],
                droppedFrames: Int, framesCarryExif: Bool, formats: [FormatRecord]) {
        self.layout = layout
        self.hardwareCost = hardwareCost
        self.videoCodecs = videoCodecs
        self.outputPixelFormats = outputPixelFormats
        self.droppedFrames = droppedFrames
        self.framesCarryExif = framesCarryExif
        self.formats = formats
    }
}
