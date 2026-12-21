import Foundation

/// The exact Whisper files the app loads, each with the size and SHA-256 it
/// must have, at one Hugging Face commit per repository. A file that does not
/// match is not kept and WhisperKit is not loaded; voice then uses Apple's
/// recognizer (`WhisperModelStore`).
enum WhisperModelManifest {
    struct File: Sendable, Equatable {
        let path: String
        let sha256: String
        let bytes: Int
    }

    static let modelRepo = "argmaxinc/whisperkit-coreml"
    static let modelCommit = "0f63a7800b00dd0226abd051b906c246e1907482"
    /// The `base.en` model: a small download, real time on A14 and later,
    /// English only, which is why `STTProviderKind` offers WhisperKit only
    /// when the app language is English.
    static let modelFolder = "openai_whisper-base.en"
    static let tokenizerRepo = "openai/whisper-base.en"
    static let tokenizerCommit = "911407f4214e0e1d82085af863093ec0b66f9cd6"

    /// The three Core ML models WhisperKit loads and their two configuration
    /// files.
    static let modelFiles: [File] = [
        File(path: "AudioEncoder.mlmodelc/analytics/coremldata.bin", sha256: "c4e096b2abd561f00b9b698401df3fbe1a0d0c8d2476ff19cb4e1995680e827e", bytes: 243),
        File(path: "AudioEncoder.mlmodelc/coremldata.bin", sha256: "e316980638e2099e83cb1a93b903717dc12b3c2168d0ab69113764c3767696ba", bytes: 347),
        File(path: "AudioEncoder.mlmodelc/metadata.json", sha256: "d6785fae31c3f86d60058c14c79902f716f106dd9e36af7d3fe78b9c34867fce", bytes: 1_863),
        File(path: "AudioEncoder.mlmodelc/model.mil", sha256: "dc74813e26fce790fe22a33dcef8be535b9dce566f38a8bdb677f5e07dcf9138", bytes: 579_125),
        File(path: "AudioEncoder.mlmodelc/model.mlmodel", sha256: "1d42038f84b508da5ce9b953302387ffedc097c346d36a56b765109002b6080e", bytes: 79_853),
        File(path: "AudioEncoder.mlmodelc/weights/weight.bin", sha256: "74f15e6d2f7694af54e90227cbf22fd6c04082638f163b78a909967b16edc1c7", bytes: 41_189_632),
        File(path: "MelSpectrogram.mlmodelc/analytics/coremldata.bin", sha256: "7f77e6457285248f99cd7aa3fd4cc2efbb17733e63e7023ac53abe1f95785d07", bytes: 243),
        File(path: "MelSpectrogram.mlmodelc/coremldata.bin", sha256: "dabdc5aa69f6ef4d97dc9499f5c30514e00e96b53b750b33a5a6471363c71662", bytes: 328),
        File(path: "MelSpectrogram.mlmodelc/metadata.json", sha256: "66a60d0babfcae566910a6d699471efde002d92205a7d349e16989ca4d6729d3", bytes: 1_848),
        File(path: "MelSpectrogram.mlmodelc/model.mil", sha256: "b8063d8e57c113472ac7c2d248e44383568a018978a753c1884ac406b997a374", bytes: 10_176),
        File(path: "MelSpectrogram.mlmodelc/weights/weight.bin", sha256: "ee77f9b67765f7abc33f16374081b2389cf1d3a89536187b241950c5a2e5d6c1", bytes: 354_080),
        File(path: "TextDecoder.mlmodelc/analytics/coremldata.bin", sha256: "e870aac5de88676c1ad93cb3939f257e6de30e5235c3f9d7686398ebecafdb8d", bytes: 243),
        File(path: "TextDecoder.mlmodelc/coremldata.bin", sha256: "4b23ff9d9fe376f2b86f9cf55af3218560a4e4d692041360510fbad490c0db43", bytes: 633),
        File(path: "TextDecoder.mlmodelc/metadata.json", sha256: "da9be60fd96a13938445fd589a54bf56f77474efd541027bfb79537ddf67d10c", bytes: 4_753),
        File(path: "TextDecoder.mlmodelc/model.mil", sha256: "e380edc70b68dc1e06c1ae19aaa8fd5f85a2b14242b9cc871ce5648cfb3ed3ce", bytes: 200_444),
        File(path: "TextDecoder.mlmodelc/model.mlmodel", sha256: "72f1214f7c8b26e467dd8233572eaa5cbe200f30a36b918d4c289f9fc8c4f401", bytes: 160_348),
        File(path: "TextDecoder.mlmodelc/weights/weight.bin", sha256: "4649599bd2d97f87ffc716e6da2f61a06c06ac5a9424dd23edc3d4bf66fb6221", bytes: 104_121_136),
        File(path: "config.json", sha256: "ab22779256bdb966a5dc4f033cb9ac6471e0e1e2574fda258655c8ad2a5ea700", bytes: 1_454),
        File(path: "generation_config.json", sha256: "ea4714d2f89ab6de18c6dead99c10fbeeb383768fa6b564d9d4d7889140d70b5", bytes: 982)
    ]

    /// The tokenizer WhisperKit reads from the top of its tokenizer folder.
    static let tokenizerFiles: [File] = [
        File(path: "tokenizer.json", sha256: "5eb60cec1e77aeeb6869a2bb5a8e01a84c3fe5d072d75369343021fe6f5310d0", bytes: 2_405_679),
        File(path: "tokenizer_config.json", sha256: "14f84bdf4b9ecdbd4738ddc81c17a1baedfc02bb93c6e049c951e15a1b40b70d", bytes: 805)
    ]

    static func modelURL(_ file: File) -> URL? {
        URL(string: "https://huggingface.co/\(modelRepo)/resolve/\(modelCommit)/\(modelFolder)/\(file.path)")
    }

    static func tokenizerURL(_ file: File) -> URL? {
        URL(string: "https://huggingface.co/\(tokenizerRepo)/resolve/\(tokenizerCommit)/\(file.path)")
    }
}
