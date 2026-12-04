// Voiceprint math, grouping and matching. The embedding helpers, match policy and enrollment minimums
// are adapted from Cicada (https://github.com/wquguru/cicada), Apache License 2.0. The grouping is new:
// Cicada labels lines as they arrive, while a finished meeting lets us cluster all lines at once.

import Foundation

enum SpeakerEmbedding {
    static let dimensions = 256

    static func normalized(_ v: [Float]) -> [Float]? {
        guard v.count == dimensions else { return nil }
        let sum = v.reduce(0) { $0 + $1 * $1 }
        guard sum.isFinite, sum > 0 else { return nil }
        let scale = sum.squareRoot()
        return v.map { $0 / scale }
    }

    /// Cosine of two unit vectors, which is their dot product.
    static func cosine(_ a: [Float], _ b: [Float]) -> Float? {
        guard a.count == dimensions, b.count == dimensions else { return nil }
        var dot: Float = 0
        for i in 0..<dimensions { dot += a[i] * b[i] }
        return dot.isFinite ? dot : nil
    }

    static func mean(_ vectors: [[Float]]) -> [Float]? {
        var sum = [Float](repeating: 0, count: dimensions)
        for v in vectors where v.count == dimensions {
            for i in 0..<dimensions { sum[i] += v[i] }
        }
        return normalized(sum)
    }

    /// The weight of what a profile already knows is capped at 20 samples, so a voice that changes
    /// (a new microphone, a cold) still moves the profile.
    static func blended(old: [Float], fresh: [Float], sampleCount: Int) -> [Float]? {
        guard old.count == dimensions, fresh.count == dimensions else { return nil }
        let weight = Float(min(max(1, sampleCount), 20))
        return normalized((0..<dimensions).map { old[$0] * weight + fresh[$0] })
    }
}

struct VoiceSample {
    let embedding: [Float]?
    let duration: Double
}

enum VoiceGrouping {
    /// Cicada's within-meeting threshold for "same person".
    static let sameVoice: Float = 0.5
    /// Shorter clips give unstable voiceprints: they may join a voice but never found one.
    static let anchorSeconds = 2.0

    /// A 0-based voice per sample, numbered by first appearance, or nil when the sample can't be placed.
    static func group(_ samples: [VoiceSample], maxVoices: Int?) -> [Int?] {
        if maxVoices == 1 { return samples.map { $0.duration > 0 ? 0 : nil } }
        let probes = samples.map { $0.embedding.flatMap(SpeakerEmbedding.normalized) }
        let anchors = samples.indices.filter { probes[$0] != nil && samples[$0].duration >= anchorSeconds }
        let clusters = averageLinkage(anchors.compactMap { probes[$0] }, maxClusters: maxVoices)
        var raw = [Int?](repeating: nil, count: samples.count)
        for (cluster, members) in clusters.enumerated() {
            for member in members { raw[anchors[member]] = cluster }
        }
        let centroids = clusters.compactMap { members in SpeakerEmbedding.mean(members.compactMap { probes[anchors[$0]] }) }
        for i in samples.indices where raw[i] == nil {
            guard let probe = probes[i] else { continue }
            let scored = centroids.enumerated().compactMap { c, centroid in SpeakerEmbedding.cosine(probe, centroid).map { (c, $0) } }
            if let best = scored.max(by: { $0.1 < $1.1 }), best.1 >= sameVoice { raw[i] = best.0 }
        }
        var number: [Int: Int] = [:]
        return raw.map { cluster in
            guard let cluster else { return nil }
            if let n = number[cluster] { return n }
            number[cluster] = number.count
            return number.count - 1
        }
    }

    /// Merges the most similar pair while it is the same voice, or while there are more clusters than
    /// allowed. Pair similarity is the mean over members, updated in place (Lance-Williams), so a meeting
    /// with hundreds of lines stays fast. Returns member indices per cluster.
    private static func averageLinkage(_ vectors: [[Float]], maxClusters: Int?) -> [[Int]] {
        let n = vectors.count
        var members = (0..<n).map { [$0] }
        var alive = [Bool](repeating: true, count: n)
        var similarity = [[Float]](repeating: [Float](repeating: 0, count: n), count: n)
        for i in 0..<n {
            for j in (i + 1)..<n {
                let s = SpeakerEmbedding.cosine(vectors[i], vectors[j]) ?? -1
                similarity[i][j] = s
                similarity[j][i] = s
            }
        }
        var count = n
        while count > 1 {
            var best: (i: Int, j: Int, s: Float)?
            for i in 0..<n where alive[i] {
                for j in (i + 1)..<n where alive[j] && similarity[i][j] > (best?.s ?? -.infinity) {
                    best = (i, j, similarity[i][j])
                }
            }
            guard let (i, j, s) = best, s >= sameVoice || count > (maxClusters ?? count) else { break }
            let wi = Float(members[i].count), wj = Float(members[j].count)
            for k in 0..<n where alive[k] && k != i && k != j {
                let merged = (wi * similarity[i][k] + wj * similarity[j][k]) / (wi + wj)
                similarity[i][k] = merged
                similarity[k][i] = merged
            }
            members[i] += members[j]
            alive[j] = false
            count -= 1
        }
        return members.indices.filter { alive[$0] }.map { members[$0] }
    }
}

struct VoiceMatchPolicy: Equatable {
    var auto: Float = 0.70
    var suggested: Float = 0.55
    var margin: Float = 0.08
}

enum VoiceMatchKind: Equatable {
    case confident
    case suggested
}

typealias VoiceMatch = (id: UUID, kind: VoiceMatchKind, similarity: Float)

enum VoiceMatching {
    /// The closest known person, if close enough to suggest. Confident only when clearly above the
    /// auto threshold and clearly ahead of the runner-up, so two similar profiles never auto-label.
    static func match(_ centroid: [Float], candidates: [(id: UUID, embedding: [Float])], policy: VoiceMatchPolicy = .init()) -> VoiceMatch? {
        let ranked = scores(centroid, candidates)
        guard let best = ranked.first else { return nil }
        return verdict(best, runnerUp: ranked.dropFirst().first?.similarity, policy: policy)
    }

    /// Matches several voices of one meeting at once, best pairs first, so no person is given to two
    /// voices. A voice that loses its first choice can still get another person, but only as a suggestion.
    static func assign(centroids: [[Float]], candidates: [(id: UUID, embedding: [Float])], policy: VoiceMatchPolicy = .init()) -> [Int: VoiceMatch] {
        let ranked = centroids.map { scores($0, candidates) }
        let pairs = ranked.enumerated()
            .flatMap { voice, list in list.map { (voice: voice, id: $0.id, similarity: $0.similarity) } }
            .sorted { $0.similarity > $1.similarity }
        var out: [Int: VoiceMatch] = [:]
        var taken: Set<UUID> = []
        for pair in pairs where out[pair.voice] == nil && !taken.contains(pair.id) {
            let rival = ranked[pair.voice].first { $0.id != pair.id }?.similarity
            guard let match = verdict((pair.id, pair.similarity), runnerUp: rival, policy: policy) else { continue }
            out[pair.voice] = match
            taken.insert(pair.id)
        }
        return out
    }

    private static func scores(_ centroid: [Float], _ candidates: [(id: UUID, embedding: [Float])]) -> [(id: UUID, similarity: Float)] {
        guard let probe = SpeakerEmbedding.normalized(centroid) else { return [] }
        return candidates
            .compactMap { c in SpeakerEmbedding.normalized(c.embedding).flatMap { SpeakerEmbedding.cosine(probe, $0) }.map { (c.id, $0) } }
            .sorted { $0.1 > $1.1 }
    }

    /// `runnerUp` may score higher than `best` when the voice's first choice went to another voice;
    /// the negative margin then keeps the match a suggestion.
    private static func verdict(_ best: (id: UUID, similarity: Float), runnerUp: Float?, policy: VoiceMatchPolicy) -> VoiceMatch? {
        guard best.similarity >= policy.suggested else { return nil }
        let clear = runnerUp.map { best.similarity - $0 >= policy.margin } ?? true
        return (best.id, best.similarity >= policy.auto && clear ? .confident : .suggested, best.similarity)
    }
}

enum VoiceEnrollment {
    static let minimumClips = 3
    static let minimumSeconds = 6.0

    /// A profile voiceprint from a person's clips, or nil when there is too little speech to trust it.
    static func centroid(of embeddings: [(embedding: [Float], duration: Double)]) -> [Float]? {
        let usable = embeddings.filter { SpeakerEmbedding.normalized($0.embedding) != nil }
        guard usable.count >= minimumClips, usable.reduce(0, { $0 + $1.duration }) >= minimumSeconds else { return nil }
        return SpeakerEmbedding.mean(usable.compactMap { SpeakerEmbedding.normalized($0.embedding) })
    }
}
