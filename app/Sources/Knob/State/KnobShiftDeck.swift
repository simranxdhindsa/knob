import AVFoundation

/// One of KnobShift's two players with its own effects:
/// player → time-stretch (tempo glide, pitch kept natural) → filters (bass, melody, treble) → KnobShift's mixer.
///
/// At normal speed the time-stretch unit passes audio through sample for sample, and the bass
/// filter rests at 10 Hz, below anything audible, so both stay connected all the time. Switching
/// effects in and out mid-song would cause a jump.
@MainActor
final class KnobShiftDeck {
    let name: String
    let player = AVAudioPlayerNode()
    /// Plays a song's separated voice beside `player` (which then plays its music), so the voice
    /// can be held back on its own while a new song comes in. Silent the rest of the time.
    let voice = AVAudioPlayerNode()
    /// Plays a leaving song's separated music while `voice` plays its separated voice, so its voice
    /// alone can slow down during a mix. Silent the rest of the time.
    let musicStem = AVAudioPlayerNode()
    /// Speed and reverb on the voice alone (the song's music keeps its own speed). At rest the
    /// speed unit passes audio through unchanged and the reverb is bypassed.
    private let voiceStretch = AVAudioUnitTimePitch()
    private let voiceRoom = AVAudioUnitReverb()
    /// The pressed down, muffled voice of a leaving song (see `voicePress`): a compressor before
    /// the speed unit and a filter after it, both on the voice alone. They are in the sound only
    /// while a leaving song plays as separated parts (see `voiceEffectsIn`).
    private let voiceSquash = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_DynamicsProcessor,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    private let voiceMuffle = AVAudioUnitEQ(numberOfBands: 3)
    private let submix = AVAudioMixerNode()
    private let stretch = AVAudioUnitTimePitch()
    private let filter = AVAudioUnitEQ(numberOfBands: 3)
    /// Transition effects for a song that is leaving, and the hall a sung mix's new song arrives
    /// in. Bypassed, so not in the sound at all, during normal playback. At 0% both pass the song
    /// through unchanged, so they can stay in after a mix. (A lo-fi distortion used to sit here:
    /// even at 0% it crushed the whole song, so it is gone.)
    private let echo = AVAudioUnitDelay()
    private let room = AVAudioUnitReverb()
    /// Where in its file this deck's current segment started.
    var startOffset: TimeInterval = 0

    init(name: String, engine: AVAudioEngine, output: AVAudioNode) {
        self.name = name
        let band = filter.bands[0]
        band.filterType = .highPass
        band.bypass = false
        band.frequency = Self.restingCutoff
        // A wide dip where vocals and melody sit, resting at 0 dB (no change).
        let melody = filter.bands[1]
        melody.filterType = .parametric
        melody.frequency = 1_500
        melody.bandwidth = 2
        melody.gain = 0
        melody.bypass = false
        // Treble fade for a leaving song, resting above anything audible.
        let treble = filter.bands[2]
        treble.filterType = .lowPass
        treble.frequency = Self.trebleRest
        treble.bypass = false
        engine.attach(player)
        engine.attach(voice)
        engine.attach(musicStem)
        // Two low passes in a row (steep, like a voice behind a wall) and a high pass that
        // thins it, all resting outside the audible range.
        for (index, type) in [AVAudioUnitEQFilterType.lowPass, .lowPass, .highPass].enumerated() {
            let muffle = voiceMuffle.bands[index]
            muffle.filterType = type
            muffle.frequency = type == .highPass ? Self.restingCutoff : Self.trebleRest
            muffle.bypass = false
        }
        engine.attach(voiceSquash)
        engine.attach(voiceMuffle)
        engine.attach(voiceStretch)
        engine.attach(voiceRoom)
        voiceRoom.loadFactoryPreset(.largeHall)
        voiceRoom.wetDryMix = 0
        for unit in [voiceSquash, voiceMuffle, voiceRoom] as [AVAudioUnitEffect] { unit.bypass = true }
        engine.attach(submix)
        engine.attach(stretch)
        engine.attach(filter)
        echo.feedback = 45
        echo.lowPassCutoff = 3_500
        room.loadFactoryPreset(.mediumHall)
        for unit in [echo, room] as [AVAudioUnitEffect] { engine.attach(unit) }
        resetTransitionEffects()
        engine.connect(player, to: submix, format: nil)
        engine.connect(voice, to: voiceSquash, format: nil)
        engine.connect(voiceSquash, to: voiceStretch, format: nil)
        engine.connect(voiceStretch, to: voiceMuffle, format: nil)
        engine.connect(voiceMuffle, to: voiceRoom, format: nil)
        engine.connect(voiceRoom, to: submix, format: nil)
        engine.connect(musicStem, to: submix, format: nil)
        engine.connect(submix, to: stretch, format: nil)
        engine.connect(stretch, to: filter, format: nil)
        engine.connect(filter, to: echo, format: nil)
        engine.connect(echo, to: room, format: nil)
        engine.connect(room, to: output, format: nil)
        applyVoicePress()
    }

    private static let restingCutoff: Float = 10
    /// Highest cutoff during a bass swap: the bass and kick are gone, vocals and melody stay.
    private static let swapCutoff: Float = 200

    var volume: Float {
        get { submix.outputVolume }
        set { submix.outputVolume = newValue }
    }

    /// Level of the separated voice, 0...1.
    var voiceLevel: Float {
        get { voice.volume }
        set { voice.volume = newValue }
    }

    /// Level of the whole file (`player`); falls to 0 while a leaving song plays as separated
    /// music and voice instead, which add up to the same sound.
    var fileLevel: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    var musicStemLevel: Float {
        get { musicStem.volume }
        set { musicStem.volume = newValue }
    }

    /// Slows the voice alone, 0...1: at 1 it plays 15% slower with its pitch dropping with it.
    var voiceTape: Double = 0 {
        didSet {
            let factor = 1 - 0.15 * min(max(voiceTape, 0), 1)
            voiceStretch.rate = Float(factor)
            voiceStretch.pitch = Float(1_200 * log2(factor))
        }
    }

    /// Presses the voice alone down, 0...1 (a "dabi dabi" voice): compressed flat, muffled as if
    /// behind a wall (low pass from 20 kHz down to 900 Hz) and thinned (high pass up to 180 Hz).
    /// The song's music is untouched. At rest the compressor's threshold sits at 0 dB, above a
    /// separated voice's peaks.
    var voicePress: Double = 0 { didSet { applyVoicePress() } }

    /// How late the voice path plays against the music path (the compressor looks ahead while it
    /// is in), so a separated voice can be started that much further into its file and stay in
    /// step. A bypassed unit adds nothing, though it still reports its delay.
    var voiceLatency: TimeInterval {
        voiceStretch.latency + (voiceEffectsIn ? voiceSquash.latency + voiceMuffle.latency + voiceRoom.latency : 0)
    }

    /// Whether the voice's own press, muffle and hall are in the sound. Out, the voice path passes
    /// the separated voice through exactly, so an arriving song's voice and music add up to its
    /// file and hand back to it with no seam. In, even at rest, the muffle shifted the voice
    /// against its music and the compressor's look ahead swallowed the last few milliseconds
    /// of the voice part: a click where it handed back to the file. Switched only while the
    /// voice is silent (before a leaving song's parts start, or with the deck stopped), since
    /// switching under a playing voice clicks.
    private(set) var voiceEffectsIn = false

    func setVoiceEffects(_ on: Bool) {
        guard on != voiceEffectsIn else { return }
        voiceEffectsIn = on
        for unit in [voiceSquash, voiceMuffle, voiceRoom] as [AVAudioUnitEffect] {
            unit.bypass = !on
            if on { unit.reset() }
        }
    }

    private func applyVoicePress() {
        let amount = min(max(voicePress, 0), 1)
        let cutoff = Float(Double(Self.trebleRest) * pow(900 / Double(Self.trebleRest), amount))
        voiceMuffle.bands[0].frequency = cutoff
        voiceMuffle.bands[1].frequency = cutoff
        voiceMuffle.bands[2].frequency = Float(Double(Self.restingCutoff) * pow(18, amount))
        let unit = voiceSquash.audioUnit
        func set(_ parameter: AudioUnitParameterID, _ rest: Double, _ full: Double) {
            AudioUnitSetParameter(unit, parameter, kAudioUnitScope_Global, 0, AudioUnitParameterValue(rest + (full - rest) * amount), 0)
        }
        // Measured on a voice: the level only ever eases down (to about 5 dB under at full,
        // more on loud lines), with no swell, because the make up gain follows the squeeze.
        set(kDynamicsProcessorParam_Threshold, 0, -24)
        set(kDynamicsProcessorParam_HeadRoom, 6, 6)
        set(kDynamicsProcessorParam_AttackTime, 0.005, 0.005)
        set(kDynamicsProcessorParam_ReleaseTime, 0.15, 0.15)
        AudioUnitSetParameter(unit, kDynamicsProcessorParam_OverallGain, kAudioUnitScope_Global, 0, AudioUnitParameterValue(8 * amount * amount), 0)
    }

    /// Hall reverb on the voice alone, 0...1.
    /// The separated voice at `speed` of normal as heard (0.85 is 15% slower, its pitch falling
    /// like tape), whatever speed the whole deck plays at to stay on the beat.
    func throwVoice(speed: Double) {
        let heard = min(max(speed, 0.5), 1)
        voiceStretch.rate = Float(heard / max(stretch.rate == 0 ? 1 : Double(stretch.rate), 0.1))
        voiceStretch.pitch = Float(1_200 * log2(heard))
    }

    /// Switching the hall in or out under a playing voice clicked, so it stays in with the other
    /// voice effects (`voiceEffectsIn`); at 0% it passes the voice unchanged.
    var voiceReverb: Double = 0 {
        didSet { voiceRoom.wetDryMix = Float(min(max(voiceReverb, 0), 1) * 100) }
    }

    /// File position where the separated parts this song arrived on run out; until then
    /// `player` holds its music alone and `voice` its voice.
    var arrivalStemsEnd: TimeInterval = 0

    /// A moment `seconds` from now that every part of every deck agrees on.
    static func startTime(after seconds: TimeInterval) -> AVAudioTime {
        AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: seconds))
    }

    func stop() {
        arrivalStemsEnd = 0
        player.stop()
        voice.stop()
        musicStem.stop()
    }

    func pause() {
        player.pause()
        voice.pause()
        musicStem.pause()
    }

    func resume() {
        player.play()
        voice.play()
        musicStem.play()
    }

    /// Playback speed with natural pitch: 1 is normal.
    var rate: Double {
        get { baseRate }
        set { baseRate = min(max(newValue, 0.5), 2); applySpeed() }
    }
    private var baseRate = 1.0

    /// The slowdown, 0...1.2: at 1 the song plays 10% slower with its natural pitch, the smooth
    /// glide KnobShift's first tempo meetings had, rather than a tape's falling pitch.
    var tape: Double = 0 { didSet { applySpeed() } }
    private static let slowdownAtFull = 0.10

    private func applySpeed() {
        let factor = 1 - Self.slowdownAtFull * min(max(tape, 0), 1.2)
        stretch.rate = Float(baseRate * factor)
        stretch.pitch = 0
    }

    /// Echo and reverb share, each 0...1.
    var echoMix: Double = 0 { didSet { echo.wetDryMix = Float(min(max(echoMix, 0), 1) * 100) } }
    var reverbMix: Double = 0 { didSet { room.wetDryMix = Float(min(max(reverbMix, 0), 1) * 100) } }

    /// Turns the transition effects on for a leaving song, with echoes `echoEvery` seconds apart
    /// and the given hall for its reverb.
    func armTransitionEffects(echoEvery: TimeInterval, hall: AVAudioUnitReverbPreset) {
        echo.delayTime = min(max(echoEvery, 0.05), 2)
        room.loadFactoryPreset(hall)
        echoMix = 0
        reverbMix = 0
        for unit in [echo, room] as [AVAudioUnitEffect] { unit.bypass = false }
    }

    /// Takes the transition effects back out of the sound. Called only when the deck is silent
    /// (loading its next song), so the echo and reverb tails of a mix always ring out.
    func resetTransitionEffects() {
        tape = 0
        echoMix = 0
        reverbMix = 0
        for unit in [echo, room] as [AVAudioUnitEffect] {
            unit.bypass = true
            unit.reset()
        }
        // The other units' memory too: one invalid sample kept every later song on this deck
        // sounding crushed until relaunch.
        for unit in [stretch, filter, voiceStretch, voiceSquash, voiceMuffle, voiceRoom] as [AVAudioUnit] { unit.reset() }
    }

    /// The rate the song plays through the speed unit at, which sets how late it comes out.
    var speedUnitRate: Double { stretch.outputFormat(forBus: 0).sampleRate }

    /// 0 keeps the full bass, 1 removes it (used to swap basslines during a blend).
    var bassCut: Double = 0 { didSet { updateFilter() } }

    /// Treble fade on a song that is leaving, as Apple Music's AutoMix does: 0 is the full song,
    /// 1 has closed a low-pass down to 1 kHz, so its top end goes first and its middle lingers.
    var sweep: Double = 0 {
        didSet { filter.bands[2].frequency = Self.trebleRest * powf(Self.trebleClosed / Self.trebleRest, Float(min(max(sweep, 0), 1))) }
    }

    private static let trebleRest: Float = 20_000
    private static let trebleClosed: Float = 1_000

    /// 1 holds back the melody and vocal range (12 dB dip around 1.5 kHz) so mostly the beats
    /// come through; 0 is the full song. Used while a new song enters under the old voice.
    var beatsOnly: Double = 0 {
        didSet { filter.bands[1].gain = -12 * Float(min(max(beatsOnly, 0), 1)) }
    }

    private func updateFilter() {
        let bass = Float(min(max(bassCut, 0), 1))
        filter.bands[0].frequency = Self.restingCutoff * powf(Self.swapCutoff / Self.restingCutoff, bass)
    }

    /// Back to plain playback after a blend. The voice effects come out here too: every caller
    /// has stopped this deck first, or it is the arriving deck, whose voice effects were never in.
    func resetEffects() {
        setVoiceEffects(false)
        rate = 1
        tape = 0
        bassCut = 0
        sweep = 0
        beatsOnly = 0
        volume = 1
        voiceLevel = 1
        fileLevel = 1
        musicStemLevel = 1
        voiceTape = 0
        voiceReverb = 0
        voicePress = 0
    }

    /// File position this deck has really reached, read from the audio engine. The player
    /// counts file samples, so this stays right while the time-stretch changes speed.
    var position: TimeInterval? {
        guard let nodeTime = player.lastRenderTime, let playerTime = player.playerTime(forNodeTime: nodeTime),
              playerTime.sampleRate > 0 else { return nil }
        return startOffset + max(0, Double(playerTime.sampleTime) / playerTime.sampleRate)
    }

    #if DEBUG
    /// Development checks only: hands the deck's finished sound (after every effect) to the
    /// demo recorder.
    func recordOutput(into recorder: KnobShiftDemoRecorder, part: String) {
        room.installTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, time in recorder.add(buffer, at: time, part: part) }
    }

    /// The separated voice alone, after its hall, at the level it is heard at (its volume is
    /// applied after this point, so the tap scales by it).
    func recordVoice(into recorder: KnobShiftDemoRecorder, part: String) {
        let voice = voice
        voiceRoom.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, time in
            recorder.add(buffer, at: time, part: part, gain: voice.volume)
        }
    }
    #endif
}
