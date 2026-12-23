import PlatformServices

struct EditedAvatarVideoRange {
    let start: PlatformVideoTime
    let end: PlatformVideoTime
    let thumbnailTime: PlatformVideoTime
    let keyFrame: Double?

    init?(duration: Double, leftTrim: Double, rightTrim: Double, keyFrame: Double?) {
        guard duration.isFinite, duration > 0, leftTrim.isFinite, rightTrim.isFinite, leftTrim >= 0, rightTrim <= 1, leftTrim < rightTrim, keyFrame?.isFinite != false else { return nil }
        guard let start = PlatformVideoTime(seconds: leftTrim * duration, timescale: 1000),
              let end = PlatformVideoTime(seconds: rightTrim * duration, timescale: 1000), start.isValid, end.isValid, start.precedes(end) else { return nil }
        self.start = start
        self.end = end
        let thumbnail = min(max(start.seconds, (keyFrame ?? leftTrim) * duration), max(start.seconds, end.seconds - 0.05))
        guard let thumbnailTime = PlatformVideoTime(seconds: thumbnail, timescale: 1000) else { return nil }
        self.thumbnailTime = thumbnailTime
        self.keyFrame = keyFrame.map { _ in max(0, thumbnailTime.seconds - start.seconds) }
    }
}
