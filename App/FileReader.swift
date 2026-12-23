import AVFoundation
import Accelerate
import MusicCore

/// Reads tags and measures sound from the user's own audio files.
enum FileReader {
    static func track(at url: URL, name: String, fallbackTitle: String) async throws -> Track {
        let asset = AVURLAsset(url: url)
        guard let audio = try await asset.loadTracks(withMediaType: .audio).first else { throw CocoaError(.fileReadCorruptFile) }
        let duration = try await asset.load(.duration).seconds
        var track = Track(title: fallbackTitle, artist: "Unknown artist", duration: duration.isFinite ? duration : 0, localFile: name)

        // Untagged files are often named "Artist - Title".
        let parts = fallbackTitle.components(separatedBy: " - ")
        if parts.count == 2 { track.artist = parts[0]; track.title = parts[1] }

        for item in (try? await asset.load(.metadata)) ?? [] {
            if item.commonKey == .commonKeyArtwork, let data = try? await item.load(.dataValue) {
                let art = url.deletingPathExtension().appendingPathExtension("art")
                if (try? data.write(to: art)) != nil { track.artworkURL = art }
                continue
            }
            guard let text = try? await item.load(.stringValue), !text.isEmpty else { continue }
            switch item.commonKey {
            case .commonKeyTitle?: track.title = text
            case .commonKeyArtist?: track.artist = text
            case .commonKeyAlbumName?: track.album = text
            case .commonKeyType?: track.genre = text
            case .commonKeyCreationDate?: track.year = Int(text.prefix(4))
            default: readVorbis(item, text, into: &track)
            }
        }
        track.quality = try await quality(of: audio)
        return track
    }

    /// FLAC tags have no common key, only names such as ARTIST.
    private static func readVorbis(_ item: AVMetadataItem, _ text: String, into track: inout Track) {
        switch (item.key as? String)?.uppercased() {
        case "TITLE": track.title = text
        case "ARTIST": track.artist = text
        case "ALBUM": track.album = text
        case "GENRE": track.genre = text
        case "DATE", "YEAR": track.year = Int(text.prefix(4))
        default: break
        }
    }

    private static func quality(of audio: AVAssetTrack) async throws -> AudioQuality {
        guard let format = try await audio.load(.formatDescriptions).first,
              let basic = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { return .lossy }
        guard [kAudioFormatFLAC, kAudioFormatAppleLossless, kAudioFormatLinearPCM].contains(basic.mFormatID) else { return .lossy }
        return basic.mSampleRate > 48_000 ? .hiRes : .lossless
    }

    /// Looks at 30 seconds from the middle of the song.
    static func sound(at url: URL) -> SoundProfile? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        let wanted = AVAudioFrameCount(min(Double(file.length), rate * 30))
        guard wanted > 4096, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: wanted) else { return nil }
        file.framePosition = max(0, (file.length - Int64(wanted)) / 2)
        guard (try? file.read(into: buffer, frameCount: wanted)) != nil, let samples = buffer.floatChannelData?[0] else { return nil }

        let window = 1024
        var loudness: [Float] = [], crossings: Float = 0
        var start = 0
        while start + window <= Int(buffer.frameLength) {
            var rms: Float = 0
            vDSP_rmsqv(samples + start, 1, &rms, vDSP_Length(window))
            loudness.append(rms)
            for i in (start + 1)..<(start + window) where (samples[i] < 0) != (samples[i - 1] < 0) { crossings += 1 }
            start += window
        }
        guard loudness.count > 1 else { return nil }
        let mean = loudness.reduce(0, +) / Float(loudness.count)
        // Sudden rises in loudness are beats and hits. More of them per second feels faster.
        let hits = zip(loudness, loudness.dropFirst()).filter { $1 > $0 * 1.3 && $1 > mean }.count
        let seconds = Double(loudness.count * window) / rate
        return SoundProfile(energy: min(1, Double(mean) / 0.3),
                            brightness: min(1, Double(crossings) / seconds / 6000),
                            pace: min(1, Double(hits) / seconds / 5))
    }
}
