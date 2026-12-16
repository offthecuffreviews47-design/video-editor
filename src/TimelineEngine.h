#pragma once

#include <algorithm>
#include <cstdint>
#include <string>
#include <vector>

namespace nocturne {

struct Rational {
    int64_t numerator{30};
    int64_t denominator{1};
    double value() const noexcept {
        return denominator == 0 ? 0.0 : static_cast<double>(numerator) / static_cast<double>(denominator);
    }
};

struct Clip {
    uint64_t id{0};
    std::string source;
    int64_t timelineStart{0};
    int64_t sourceIn{0};
    int64_t sourceOut{0};
    double playbackRate{1.0};
    bool enabled{true};
    int32_t trackIndex{0};
    uint64_t linkedClipId{0};
    int64_t duration() const noexcept { return std::max<int64_t>(0, sourceOut - sourceIn); }
    int64_t timelineEnd() const noexcept { return timelineStart + static_cast<int64_t>(duration() / std::max(0.000001, playbackRate)); }
};

class TimelineEngine {
public:
    explicit TimelineEngine(Rational frameRate = {30, 1});
    const Rational& frameRate() const noexcept { return frameRate_; }
    void setFrameRate(Rational rate);
    const std::vector<Clip>& clips() const noexcept { return clips_; }
    uint64_t insert(std::string source, int64_t sourceDurationFrames, int64_t timelineStart = -1, int32_t trackIndex = 0);
    bool replaceAll(std::vector<Clip> clips, bool createUndoSnapshot = true);
    uint64_t duplicateToTrack(uint64_t clipId, int32_t trackIndex);
    bool removeClip(uint64_t clipId);
    bool removeLinkedClips(uint64_t clipId);
    bool split(uint64_t clipId, int64_t timelineFrame);
    bool trimLeft(uint64_t clipId, int64_t newTimelineStart);
    bool trimRight(uint64_t clipId, int64_t newTimelineEnd);
    bool move(uint64_t clipId, int64_t newTimelineStart, bool ripple);
    bool rippleDelete(uint64_t clipId);
    int64_t duration() const noexcept;
    bool undo();
    bool redo();
private:
    struct Snapshot { std::vector<Clip> clips; uint64_t nextId; };
    Rational frameRate_;
    std::vector<Clip> clips_;
    uint64_t nextId_{1};
    std::vector<Snapshot> undo_;
    std::vector<Snapshot> redo_;
    void checkpoint();
    void sort();
    Clip* find(uint64_t id);
};

} // namespace nocturne
