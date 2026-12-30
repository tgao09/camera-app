#if canImport(FilmEngineC)
import CamCore
import FilmEngineC
import Foundation
import Synchronization

/// What the light passes through on its way from the film to the eye.
enum FilmMedium: Equatable {
    case print, paper, slide

    init(_ film: FilmSettings) {
        switch film.printID {
        case nil: self = .slide
        case "vc_bw_multigrade": self = .paper
        default: self = .print
        }
    }

    var value: ff_medium_kind_t {
        switch self {
        case .print: FF_MEDIUM_TRANSMISSION_PRINT
        case .paper: FF_MEDIUM_REFLECTION_PAPER_VC
        case .slide: FF_MEDIUM_DIRECT_VIEW
        }
    }

    /// More print light always means a brighter picture. The engine has two fields for it: a print with fixed tone
    /// only reads the trim, the others only the exposure, and black and white paper gets darker with more light.
    func printLight(_ stops: Double) -> (exposure: Float, trim: Float) {
        switch self {
        case .print: (0, Float(stops))
        case .paper: (Float(-stops), 0)
        case .slide: (Float(stops), 0)
        }
    }
}

/// The engine keeps the pointers it gets, so the few names there are stay in memory for good.
enum FilmEngineNames {
    private struct Name: @unchecked Sendable { let pointer: UnsafePointer<CChar> }   // never written after it is made
    private static let names = Mutex<[String: Name]>([:])

    static func pointer(_ text: String) -> UnsafePointer<CChar>? {
        names.withLock { names -> Name? in
            if let known = names[text] { return known }
            guard let copy = strdup(text) else { return nil }
            let name = Name(pointer: UnsafePointer(copy))
            names[text] = name
            return name
        }?.pointer
    }
}

extension FilmSettings {
    /// Settings for a moving picture. `recordedWidth` corrects the grain in a preview that is smaller than the file.
    func stream(width: Int, height: Int, recordedWidth: Int, realtime: Bool, frameIndex: Int) -> ff_stream_desc_t {
        let medium = FilmMedium(self), light = medium.printLight(printEV)
        var s = ff_stream_desc_t()
        ff_stream_desc_init_default(&s)
        s.stock_id = FilmEngineNames.pointer(stockID)
        s.print_id = printID.flatMap(FilmEngineNames.pointer)
        s.medium = medium.value
        s.display_gamut = FF_GAMUT_DISPLAY_P3
        s.display_transfer = FF_TRANSFER_LINEAR
        s.print_tone_mode = UInt32(FF_PRINT_TONE_FIXED.rawValue)
        s.delivery_intent = UInt32(FF_DELIVERY_SDR_BOUNDED.rawValue)
        s.ring_depth = UInt32(FilmEngineFrames.limit + 1)
        s.realtime = realtime ? 1 : 0
        s.enable_temporal_stats = 0
        s.apply_ema_auto_exposure = 0
        s.exposure_ev = Float(exposureEV)
        s.print_exposure_ev = light.exposure
        s.print_user_trim_ev = light.trim
        s.push_pull_stops = Float(pushPullStops)
        s.grain_scale = Float(grain)
        s.halation_scale = Float(halation)
        if let tone {
            // Without the saturation: with it the engine leaves its fast way for live pictures. The app takes the color
            // out of the light before it gets here, see `FilmTone.lessColour`.
            s.scene_shadows = Float(tone.shadows)
            s.output_softness_scale = Float(tone.softness)
            s.grain_colour_scale = Float(tone.grainColour)
        }
        s.gate_width_mm = Float(gateWidthMM)
        // Without it the engine takes the film's own height, and grain and halation get the wrong size.
        s.gate_height_mm = Float(gateWidthMM * Double(height) / Double(width))
        s.export_width_px = UInt32(recordedWidth)
        // New grain for every frame, and the same grain when the same frame is rendered again.
        s.freeze_grain = 1
        s.base_frame_seed = UInt32(truncatingIfNeeded: frameIndex) &+ 1
        return s
    }

    /// Settings for a photo of `width` x `height`, whichever strip of it is rendered.
    func still(width: Int, height: Int, seed: UInt32) -> ff_graph_desc_t {
        let medium = FilmMedium(self), light = medium.printLight(printEV)
        var g = ff_graph_desc_t()
        ff_graph_desc_init_default(&g)
        g.stock_id = FilmEngineNames.pointer(stockID)
        g.print_or_paper_id = printID.flatMap(FilmEngineNames.pointer)
        g.medium = medium.value
        g.display_gamut = FF_GAMUT_DISPLAY_P3
        g.display_transfer = FF_TRANSFER_LINEAR
        g.print_tone_mode = UInt32(FF_PRINT_TONE_FIXED.rawValue)
        g.delivery_intent = UInt32(FF_DELIVERY_SDR_BOUNDED.rawValue)
        g.auto_expose = 0
        g.exposure_ev = Float(exposureEV)
        g.print_exposure_ev = light.exposure
        g.print_user_trim_ev = light.trim
        g.push_pull_stops = Float(pushPullStops)
        g.grain_scale = Float(grain * Self.stillGrain)
        g.halation_scale = Float(halation)
        if let tone {
            g.scene_saturation_offset = Float(tone.saturation - 1)
            g.scene_shadows = Float(tone.shadows)
            g.output_softness_scale = Float(tone.softness)
            g.grain_colour_scale = Float(tone.grainColour)
        }
        g.gate_width_mm = Float(gateWidthMM)
        g.gate_height_mm = Float(gateWidthMM * Double(height) / Double(width))
        g.lens_bloom_strength = Float(mist * 0.35)
        g.lens_bloom_sigma_px = Float(0.012 * Double(width))
        g.lens_vignette_cos4 = Float(vignette)
        g.frame_seed = seed
        return g
    }

    /// Phone photos look finer than film at the same size. Check C on the phone settles this number.
    static let stillGrain = 2.0
}

extension FrameColour {
    /// The matrix from this frame's primaries to Rec.2020 for the engine's own Apple Log reader, or nil if it can't read
    /// the frame: it only knows 10-bit video range with the BT.2020 matrix.
    var filmEngineMatrix: [Double]? {
        guard transfer == .appleLog, matrix == .bt2020, !isFullRange, bitDepth == 10 else { return nil }
        return switch primaries {
        case .appleWideGamut: Gamut.awgTo2020.rows
        case .rec2020: [1, 0, 0, 0, 1, 0, 0, 0, 1]
        case .displayP3: Gamut.awgTo2020.times(Gamut.p3ToAWG).rows
        case .rec709: Gamut.awgTo2020.times(Gamut.rec709ToAWG).rows
        }
    }
}
#endif
