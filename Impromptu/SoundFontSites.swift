import Foundation

struct SoundFontSite {
    let name: LocalizedStringResource
    let description: LocalizedStringResource
    let url: URL
}

enum SoundFontSites {
    static let all: [SoundFontSite] = [
        .init(name: "settings.soundfont.sites.musical_artifacts.name",
              description: "settings.soundfont.sites.musical_artifacts.description",
              url: URL(string: "https://musical-artifacts.com/artifacts?formats=sf2")!),
        .init(name: "settings.soundfont.sites.musescore.name",
              description: "settings.soundfont.sites.musescore.description",
              url: URL(string: "https://musescore.org/en/handbook/3/soundfonts-and-sfz-files#list")!),
        .init(name: "settings.soundfont.sites.hugging_face.name",
              description: "settings.soundfont.sites.hugging_face.description",
              url: URL(string: "https://huggingface.co/datasets/projectlosangeles/soundfonts4u")!)
    ]
}
