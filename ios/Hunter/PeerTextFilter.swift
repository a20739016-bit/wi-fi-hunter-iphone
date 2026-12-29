/*
Adapted from permissionlesstech/bitchat-android MeshPeerListSheet.kt,
commit 4cdfbed065d339afe08b113b6d5d4260c5de643d, search/matches section.
Changes: extracted pure helper, Russian ё/е folding, added result-card adapter.
MIT License

Copyright (c) 2025

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/
import Foundation

// Swift port of the same licensed predicate used on Android.
enum PeerTextFilter {
    private static func normalized(_ value: String) -> String {
        value.replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "Ё", with: "Е")
    }
    static func matches(_ query: String, _ texts: String?...) -> Bool {
        let search = normalized(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let isSearching = !search.isEmpty
        return !isSearching || texts.contains { text in
            guard let text else { return false }
            return normalized(text).range(of: search, options: .caseInsensitive) != nil
        }
    }
    static func filter(_ people: [SearchPerson], query: String) -> [SearchPerson] {
        people.filter { p in
            let summary = (p.card ?? p.preview?.card).map { c in c.confirmed?.summary(c.category, offset: c.utcOffsetMinutes) ?? c.topic }
            return matches(query, p.title, summary)
        }
    }
}
