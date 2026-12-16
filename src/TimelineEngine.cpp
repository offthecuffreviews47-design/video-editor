#include "TimelineEngine.h"
#include <cmath>
#include <numeric>
#include <utility>
#include <unordered_set>

namespace nocturne {

TimelineEngine::TimelineEngine(Rational rate) { setFrameRate(rate); }
void TimelineEngine::setFrameRate(Rational rate) {
    if (rate.numerator <= 0 || rate.denominator <= 0) return;
    const auto divisor = std::gcd(rate.numerator, rate.denominator);
    const Rational normalized{rate.numerator / divisor, rate.denominator / divisor};
    if (normalized.numerator == frameRate_.numerator && normalized.denominator == frameRate_.denominator) return;
    const long double scale =
        (static_cast<long double>(normalized.numerator) * frameRate_.denominator) /
        (static_cast<long double>(normalized.denominator) * frameRate_.numerator);
    for (auto& clip : clips_) {
        clip.timelineStart = static_cast<int64_t>(std::llround(clip.timelineStart * scale));
        clip.sourceIn = static_cast<int64_t>(std::llround(clip.sourceIn * scale));
        clip.sourceOut = static_cast<int64_t>(std::llround(clip.sourceOut * scale));
    }
    frameRate_ = normalized;
}
void TimelineEngine::checkpoint() {
    undo_.push_back({clips_, nextId_});
    if (undo_.size() > 128) undo_.erase(undo_.begin());
    redo_.clear();
}
void TimelineEngine::sort() {
    std::stable_sort(clips_.begin(), clips_.end(), [](const Clip& a, const Clip& b) {
        if(a.timelineStart!=b.timelineStart) return a.timelineStart<b.timelineStart;
        if(a.trackIndex!=b.trackIndex) return a.trackIndex<b.trackIndex;
        return a.id<b.id;
    });
}
Clip* TimelineEngine::find(uint64_t id) {
    for (auto& clip : clips_) if (clip.id == id) return &clip;
    return nullptr;
}
uint64_t TimelineEngine::insert(std::string source, int64_t sourceDurationFrames, int64_t start, int32_t trackIndex) {
    if (source.empty() || sourceDurationFrames <= 0 || trackIndex < 0) return 0;
    checkpoint();
    int64_t trackEnd=0;
    for(const auto& clip:clips_) if(clip.trackIndex==trackIndex) trackEnd=std::max(trackEnd,clip.timelineEnd());
    const int64_t position = start < 0 ? trackEnd : std::max<int64_t>(0, start);
    const uint64_t id = nextId_++;
    for (auto& clip : clips_) {
        if (clip.trackIndex==trackIndex && clip.timelineStart >= position) clip.timelineStart += sourceDurationFrames;
    }
    clips_.push_back({id, std::move(source), position, 0, sourceDurationFrames, 1.0, true, trackIndex});
    sort();
    return id;
}
bool TimelineEngine::replaceAll(std::vector<Clip> clips, bool createUndoSnapshot) {
    std::unordered_set<uint64_t> ids;
    uint64_t nextId = 1;
    for (const auto& clip : clips) {
        if (clip.id == 0 || clip.source.empty() || clip.timelineStart < 0 ||
            clip.sourceIn < 0 || clip.sourceOut <= clip.sourceIn || clip.trackIndex < 0 ||
            !std::isfinite(clip.playbackRate) || clip.playbackRate <= 0 ||
            !ids.insert(clip.id).second) return false;
        if (clip.id >= nextId) nextId = clip.id + 1;
    }
    if (createUndoSnapshot) checkpoint();
    else { undo_.clear(); redo_.clear(); }
    clips_ = std::move(clips);
    nextId_ = nextId;
    sort();
    return true;
}
uint64_t TimelineEngine::duplicateToTrack(uint64_t id, int32_t trackIndex) {
    Clip* original=find(id);
    if(!original || trackIndex<0) return 0;
    checkpoint();
    original=find(id);
    Clip copy=*original;
    const uint64_t duplicateId=nextId_++;
    copy.id=duplicateId;
    copy.trackIndex=trackIndex;
    copy.linkedClipId=id;
    clips_.push_back(std::move(copy));
    sort();
    return duplicateId;
}
bool TimelineEngine::removeClip(uint64_t id) {
    auto it=std::find_if(clips_.begin(),clips_.end(),[id](const Clip& c){return c.id==id;});
    if(it==clips_.end()) return false;
    checkpoint();
    clips_.erase(std::find_if(clips_.begin(),clips_.end(),[id](const Clip& c){return c.id==id;}));
    return true;
}
bool TimelineEngine::removeLinkedClips(uint64_t id) {
    const auto matches=[id](const Clip& clip){return clip.trackIndex>0 && (clip.trackIndex%2)==1 && clip.linkedClipId==id;};
    if(std::none_of(clips_.begin(),clips_.end(),matches)) return false;
    checkpoint();
    clips_.erase(std::remove_if(clips_.begin(),clips_.end(),matches),clips_.end());
    return true;
}
bool TimelineEngine::split(uint64_t id, int64_t frame) {
    Clip* clip = find(id);
    if (!clip) return false;
    const int64_t offset = frame - clip->timelineStart;
    const int64_t sourceOffset = static_cast<int64_t>(std::llround(offset * clip->playbackRate));
    if (sourceOffset <= 0 || sourceOffset >= clip->duration()) return false;
    checkpoint();
    clip = find(id);
    Clip right = *clip;
    right.id = nextId_++;
    right.sourceIn += sourceOffset;
    right.timelineStart = frame;
    clip->sourceOut = clip->sourceIn + sourceOffset;
    clips_.push_back(std::move(right));
    sort();
    return true;
}
bool TimelineEngine::trimLeft(uint64_t id, int64_t start) {
    Clip* clip = find(id);
    if (!clip) return false;
    const int64_t delta = start - clip->timelineStart;
    const int64_t sourceDelta = static_cast<int64_t>(std::llround(delta * clip->playbackRate));
    if (sourceDelta <= -clip->sourceIn || sourceDelta >= clip->duration()) return false;
    checkpoint(); clip = find(id);
    clip->timelineStart = std::max<int64_t>(0, start);
    clip->sourceIn += sourceDelta;
    return true;
}
bool TimelineEngine::trimRight(uint64_t id, int64_t end) {
    Clip* clip = find(id);
    if (!clip) return false;
    const int64_t newDuration = static_cast<int64_t>(std::llround((end - clip->timelineStart) * clip->playbackRate));
    if (newDuration <= 0 || newDuration > clip->duration()) return false;
    checkpoint(); clip = find(id); clip->sourceOut = clip->sourceIn + newDuration;
    return true;
}
bool TimelineEngine::move(uint64_t id, int64_t start, bool ripple) {
    Clip* clip = find(id);
    if (!clip || start < 0) return false;
    const int64_t oldStart = clip->timelineStart;
    if (oldStart == start) return true;
    checkpoint(); clip = find(id); clip->timelineStart = start;
    if (ripple) {
        const int64_t delta = start - oldStart;
        for (auto& other : clips_) if (other.id != id && other.trackIndex==clip->trackIndex && other.timelineStart >= oldStart + clip->duration()) other.timelineStart = std::max<int64_t>(0, other.timelineStart + delta);
    }
    sort();
    return true;
}
bool TimelineEngine::rippleDelete(uint64_t id) {
    auto it = std::find_if(clips_.begin(), clips_.end(), [id](const Clip& c){ return c.id == id; });
    if (it == clips_.end()) return false;
    const int64_t start = it->timelineStart, length = it->timelineEnd() - start;
    const int32_t trackIndex=it->trackIndex;
    checkpoint();
    clips_.erase(std::find_if(clips_.begin(), clips_.end(), [id](const Clip& c){ return c.id == id; }));
    for (auto& clip : clips_) if (clip.trackIndex==trackIndex && clip.timelineStart >= start + length) clip.timelineStart -= length;
    return true;
}
int64_t TimelineEngine::duration() const noexcept {
    int64_t end = 0;
    for (const auto& clip : clips_) if (clip.enabled) end = std::max(end, clip.timelineEnd());
    return end;
}
bool TimelineEngine::undo() {
    if (undo_.empty()) return false;
    redo_.push_back({clips_, nextId_});
    auto state = std::move(undo_.back()); undo_.pop_back();
    clips_ = std::move(state.clips); nextId_ = state.nextId; return true;
}
bool TimelineEngine::redo() {
    if (redo_.empty()) return false;
    undo_.push_back({clips_, nextId_});
    auto state = std::move(redo_.back()); redo_.pop_back();
    clips_ = std::move(state.clips); nextId_ = state.nextId; return true;
}

} // namespace nocturne
