import Foundation

/// Optional, local regression inputs. Never compiled into the app.
enum PracticeFiles {
    private static let music=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music")
    static let midi=music.appendingPathComponent("GarageBand/夜的第七章.mid")
    static let backing=music.appendingPathComponent("GarageBand/夜的第七章-节奏低频精修/夜的第七章-纯伴奏.m4a")
    static let recording=music.appendingPathComponent("网易云音乐/周杰伦 (Feat. 潘儿) - 夜的第七章.flac")
}
