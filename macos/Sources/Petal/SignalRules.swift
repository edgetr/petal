import Foundation

/// What apps signal to the dock, as rules without AppKit (checked by checks/SignalRulesCheck.swift): which player's song
/// the dock shows.
enum SignalRules {
    /// Which of the players that have a song the dock shows, from whether each is playing (in the order they were
    /// asked): the first one playing, else the first one paused. None when none has a song.
    static func shownPlayer(playing: [Bool]) -> Int? {
        playing.firstIndex(of: true) ?? (playing.isEmpty ? nil : 0)
    }
}
