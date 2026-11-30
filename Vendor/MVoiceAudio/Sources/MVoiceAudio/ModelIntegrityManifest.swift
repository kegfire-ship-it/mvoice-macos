// Сгенерировано scripts/model-manifest.py — руками не править.
// Ревизия Hugging Face, размер и SHA-256 каждого файла, который mVoice качает для модели.

extension ModelIntegrity {
    static let generatedManifests: [String: Manifest] = [
        "FluidInference/parakeet-ctc-110m-coreml": Manifest(
            revision: "accdafd8cf8a2ff1cabe3c11e54416b405d409aa",
            files: [
                File(path: "AudioEncoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "8906c823e9bb3bf6b16d9f0308f98cd70573526333ad85dd767dc3f9ae6b25fa"),
                File(path: "AudioEncoder.mlmodelc/coremldata.bin", size: 505, sha256: "a88b002b58193b4c31211754cdfdf220a85f9651dc61caf336ab84400cbc191a"),
                File(path: "AudioEncoder.mlmodelc/metadata.json", size: 3456, sha256: "4f288bfe5cbe867ef1e592cdae33578b2fe59ada69182fc12209879558f985c2"),
                File(path: "AudioEncoder.mlmodelc/model.mil", size: 1060924, sha256: "2f84ef93a69115e55f3b5d8ce695b3c937de1833d4d229620634fae967cd587e"),
                File(path: "AudioEncoder.mlmodelc/weights/weight.bin", size: 100778304, sha256: "af0734b4a5d7465ad9e8bb170f0c53c5e6b91ebb75a9bdf88d3f59ae4ad6aebd"),
                File(path: "MelSpectrogram.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "22f2a8cba1de25c984050566b534a1d8caf22a82f9fe6c1c6f3149a0dd7e8ae3"),
                File(path: "MelSpectrogram.mlmodelc/coremldata.bin", size: 330, sha256: "3a32ec67c76aa0aa2faef518413c311493e89aeb7fa11289fa4b8653ab8a160c"),
                File(path: "MelSpectrogram.mlmodelc/metadata.json", size: 1962, sha256: "5e11d21a65c02bcfc37db43e941978e5d60d59e0efeadfda08e41f33b4f835d3"),
                File(path: "MelSpectrogram.mlmodelc/model.mil", size: 12584, sha256: "0a7cb5693b39667295218bac5c7c09053f6bcd4b32699a83d06ac35d14ac6b79"),
                File(path: "MelSpectrogram.mlmodelc/weights/weight.bin", size: 567712, sha256: "0a89c055bfde9022029d3cc59a23e949385e063974460d8eaec3a7614c3eaaa8"),
                File(path: "config.json", size: 121, sha256: "1fd77c83ea89285c242608d95a7992f146867481adc3938be730a064f3a63305"),
                File(path: "ctc_head_metadata.json", size: 382, sha256: "26100793bc6d3642d345cc52d7b8611d11510fa870d4d66ad93b204e0ba29d2e"),
                File(path: "special_tokens_map.json", size: 279, sha256: "af8c98917af6cb493513e5f1f8a35efdc28fa82cac15b2bb5f065d64f8bc904d"),
                File(path: "tokenizer.json", size: 360106, sha256: "9f7c517c0bf644b1b690ab037bab4d4c53aecd38e047e7154d011013ab9160db"),
                File(path: "tokenizer_config.json", size: 632, sha256: "7a29ed0fec88768d8666d65be8dc00ae41a60c4b7758c4df99a912108e62a23a"),
                File(path: "vocab.json", size: 16086, sha256: "319d386eead79aadc80df9c3ecc8340d1a727efb7c02a8847eb940380dd61e1f"),
            ]),
        "FluidInference/parakeet-realtime-eou-120m-coreml/160ms": Manifest(
            revision: "40a23f4c0b333aa17ad8c0f2ea47ec2347f2f355",
            files: [
                File(path: "160ms/decoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "3996975a8cbc1949159c55605b3132b39b2484f51acbd55d796d93c70de02b49"),
                File(path: "160ms/decoder.mlmodelc/coremldata.bin", size: 497, sha256: "c3ccbff963d8cf07e2be2bd56ea3384a89ea49628922c6bd95ff62e2ae57dc34"),
                File(path: "160ms/decoder.mlmodelc/metadata.json", size: 3283, sha256: "0977480649f2756894b0acfe2fdf4231a991f25e3fe02562bfb71b65ca944575"),
                File(path: "160ms/decoder.mlmodelc/model.mil", size: 7409, sha256: "b7c084a35bdbc887d69d6226cd533e2c11b2792c37d7352cf878f9f6f3c13555"),
                File(path: "160ms/decoder.mlmodelc/weights/weight.bin", size: 7873600, sha256: "0b4cacecdcd9df79ab1e56de67230baf5a8664d2afe0bb8f3408eefa972cb2f4"),
                File(path: "160ms/decoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 7873600, sha256: "0b4cacecdcd9df79ab1e56de67230baf5a8664d2afe0bb8f3408eefa972cb2f4"),
                File(path: "160ms/decoder.mlpackage/Manifest.json", size: 617, sha256: "fa5f228d318c87e9615665c69f6e04857a974c01d6044bf8ae0c1d9dbf77b4a7"),
                File(path: "160ms/joint_decision.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "5bca32ad130dcad6605cc00044c752aa5b45ef57d14c17f2d1a2fa49d6cf55b5"),
                File(path: "160ms/joint_decision.mlmodelc/coremldata.bin", size: 493, sha256: "22d4abc4625b935ee035b5f8ce7cb28d1041b9b01c12173e287bf4b5f5d99625"),
                File(path: "160ms/joint_decision.mlmodelc/metadata.json", size: 3181, sha256: "e970ae87137730020690d24d971813db3633bbdfed602d43b6a9c84deced6dc8"),
                File(path: "160ms/joint_decision.mlmodelc/model.mil", size: 9608, sha256: "45e8590bc87e34c162b547e43a4f60e64db15b017f48395d7835a6867884804f"),
                File(path: "160ms/joint_decision.mlmodelc/weights/weight.bin", size: 2794182, sha256: "7039b2010a269153f5a96edf28637f921a86ef8822f248f2d6712f7a6bce84b4"),
                File(path: "160ms/joint_decision.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 2794182, sha256: "7039b2010a269153f5a96edf28637f921a86ef8822f248f2d6712f7a6bce84b4"),
                File(path: "160ms/joint_decision.mlpackage/Manifest.json", size: 617, sha256: "da0482f4cf919f259b33e40be7dbb68836a9a62805cb5a67fd4b131b4e83dce9"),
                File(path: "160ms/parakeet_eou_preprocessor.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "f4ada8b0b99ac1d2ba7acbffacfbbf1a06cb69d30e9410d237ee0aa4c2b0ad63"),
                File(path: "160ms/parakeet_eou_preprocessor.mlmodelc/coremldata.bin", size: 422, sha256: "dc7252fa47622fe39577361233627062019a3bb740fdbb5366a7bae09df0ec5e"),
                File(path: "160ms/parakeet_eou_preprocessor.mlmodelc/metadata.json", size: 2764, sha256: "fa11b4f8de8d0f80aa6db5b82dd4dc42440a628e7d0969dfb00f60214882d197"),
                File(path: "160ms/parakeet_eou_preprocessor.mlmodelc/weights/weight.bin", size: 1184512, sha256: "009bba4fde82dc55db9b55d77cf3ba5f791ce366c49f079285fe25a3b6e2291d"),
                File(path: "160ms/parakeet_eou_preprocessor.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 592384, sha256: "f257ad1ac11575d73a6ffda555319b2c96b0a224f0dc03ddd8c62950e9b18e53"),
                File(path: "160ms/parakeet_eou_preprocessor.mlpackage/Manifest.json", size: 617, sha256: "c4cf7011a306923772a4d843d404dab36167ccd0e4d97cc01fe09035bdee7072"),
                File(path: "160ms/streaming_encoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "a981b257db79b4f86e6fa06a92562160a0ae71554746c24af24d8634b85f0356"),
                File(path: "160ms/streaming_encoder.mlmodelc/coremldata.bin", size: 670, sha256: "e762abc60d999bcd10aab985b68191a602f2e8e03165cf08671c60f93936037a"),
                File(path: "160ms/streaming_encoder.mlmodelc/metadata.json", size: 5327, sha256: "75be31534cdd91711b08ba3a46046523eb9be9909618cd569cce1ea79e842a95"),
                File(path: "160ms/streaming_encoder.mlmodelc/model.mil", size: 639646, sha256: "709f9280eb0bba1fd698cc252275ba802885c2c53cdb60d399277281dac09b5d"),
                File(path: "160ms/streaming_encoder.mlmodelc/weights/weight.bin", size: 212691776, sha256: "12cd781a4300b52b6687587b7d8e37e0ce5c8ccb1dbea036008275e6abf5070c"),
                File(path: "160ms/streaming_encoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 212691776, sha256: "12cd781a4300b52b6687587b7d8e37e0ce5c8ccb1dbea036008275e6abf5070c"),
                File(path: "160ms/streaming_encoder.mlpackage/Manifest.json", size: 617, sha256: "6a674df407900009a2a42291fd018b126dabfce19eecca6d1b51fa3346e1a7db"),
                File(path: "160ms/vocab.json", size: 17437, sha256: "83fd42ad33dae1bd3ceee6c0bb6c625f314cf0b2dc8430be441ac1e2643d5c36"),
            ]),
        "FluidInference/parakeet-tdt-0.6b-v2-coreml": Manifest(
            revision: "ee09c569f73759e6d44c9bd16766f477b2b36d39",
            files: [
                File(path: "Decoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "46de1a6fe2e49d19a2125bc91acf020df7f2aea84ba821532aade8427a440b05"),
                File(path: "Decoder.mlmodelc/coremldata.bin", size: 554, sha256: "d200ca07694a347f6d02a3886a062ae839831e094e443222f2e48a14945966a8"),
                File(path: "Decoder.mlmodelc/metadata.json", size: 3427, sha256: "90a279b822496316458febc0ce761ab05954fadd9d66aa97bea077a35fc8f2b2"),
                File(path: "Decoder.mlmodelc/model.mil", size: 13106, sha256: "7b95a5a6b672c652000348a67b6d4d92bb8e176b978c6666fe73c28a4d7ec579"),
                File(path: "Decoder.mlmodelc/weights/weight.bin", size: 14429952, sha256: "27d26890221d82322c1092fd99d7b40578e435d5cf4b83c887c42603caf97aba"),
                File(path: "Encoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105"),
                File(path: "Encoder.mlmodelc/coremldata.bin", size: 485, sha256: "4def7aa848599ad0e17a8b9a982edcdbf33cf92e1f4b798de32e2ca0bc74b030"),
                File(path: "Encoder.mlmodelc/metadata.json", size: 2926, sha256: "58222fbc48c13c49d9715567803cd50cb9c23e4360462e0f8ffcea59a2c73c63"),
                File(path: "Encoder.mlmodelc/model.mil", size: 959769, sha256: "ed7b19156ca29fa7dfd6891deb9fda4b0e8893f68597c985d135736546a43808"),
                File(path: "Encoder.mlmodelc/weights/weight.bin", size: 445187200, sha256: "4adc7ad44f9d05e1bffeb2b06d3bb02861a5c7602dff63a6b494aed3bf8a6c3e"),
                File(path: "JointDecision.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "f1183ba213bb94a918c8d2cad19ab045320618f97f6ca662245b3936d7b090f7"),
                File(path: "JointDecision.mlmodelc/coremldata.bin", size: 534, sha256: "e2c6752f1c8cf2d3f6f26ec93195c9bfa759ad59edf9f806696a138154f96f11"),
                File(path: "JointDecision.mlmodelc/metadata.json", size: 2936, sha256: "ba8d309417b9acd4a175fdb15687de6a941db2f5b06666a60e7cf3cc8e2d3c3c"),
                File(path: "JointDecision.mlmodelc/model.mil", size: 9722, sha256: "93bf82042235127cb81ab537dcae47a1c2e7e242ce4ffdaf772981b45eedc4f0"),
                File(path: "JointDecision.mlmodelc/weights/weight.bin", size: 3453388, sha256: "ca22a65903a05e64137677da608077578a8606090a598abf4875fa6199aaa19d"),
                File(path: "Preprocessor.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "03ab3c1327a054c54c07a40325db967ec574f2c91dcc8192bfa44aa561bcf2d8"),
                File(path: "Preprocessor.mlmodelc/coremldata.bin", size: 494, sha256: "d88ea1fc349459c9e100d6a96688c5b29a1f0d865f544be103001724b986b6d6"),
                File(path: "Preprocessor.mlmodelc/metadata.json", size: 2974, sha256: "fb16c581ff5e1b962e7cb2181ed892cd32f9f84c12b6e80ff3e089f28e35bcbb"),
                File(path: "Preprocessor.mlmodelc/model.mil", size: 27166, sha256: "3e06d16fd061294c8a75be68c43a3b1ed1f593d4a9c35249e9cdbccadc59721e"),
                File(path: "Preprocessor.mlmodelc/weights/weight.bin", size: 298880, sha256: "a5f7df6c7f47147ae9486fe18cc7792f9a44d093ec3c6a11e91ef2dc363c48dc"),
                File(path: "config.json", size: 3, sha256: "ca3d163bab055381827226140568f3bef7eaac187cebd76878e0b63e9e442356"),
                File(path: "parakeet_vocab.json", size: 18762, sha256: "57019fe3c745772ca83a1b048a4bb951cd51329504ea33d4d83316b96e279a97"),
            ]),
        "FluidInference/parakeet-tdt-0.6b-v3-coreml": Manifest(
            revision: "7dd20fe6b1797d35f5e3307e8b1732d9a178edfe",
            files: [
                File(path: "Decoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "4238c4e81ecd0dc94bd7dfbb60f7e2cc824107c1ffe0387b8607b72833dba350"),
                File(path: "Decoder.mlmodelc/coremldata.bin", size: 554, sha256: "18647af085d87bd8f3121c8a9b4d4564c1ede038dab63d295b4e745cf2d7fb99"),
                File(path: "Decoder.mlmodelc/metadata.json", size: 3427, sha256: "a39e93cd8371b8ded92635c7804fcd0590f0d1dd9415c6d19a0484be073077d9"),
                File(path: "Decoder.mlmodelc/model.mil", size: 13110, sha256: "ef2a0a281695398a62fde86ac269c68f73d5b578d7ed3b31f2ba91a2d1ea1f35"),
                File(path: "Decoder.mlmodelc/weights/weight.bin", size: 23604992, sha256: "48adf0f0d47c406c8253d4f7fef967436a39da14f5a65e66d5a4b407be355d41"),
                File(path: "Encoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105"),
                File(path: "Encoder.mlmodelc/coremldata.bin", size: 485, sha256: "d48034a167a82e88fc3df64f60af963ab3983538271175b8319e7d5720a0fb86"),
                File(path: "Encoder.mlmodelc/metadata.json", size: 2921, sha256: "da24da9cca943fb29d7fa8e376d57fca7cb3aa08ca51b956b0b0e56813f087e9"),
                File(path: "Encoder.mlmodelc/model.mil", size: 959769, sha256: "ed7b19156ca29fa7dfd6891deb9fda4b0e8893f68597c985d135736546a43808"),
                File(path: "Encoder.mlmodelc/weights/weight.bin", size: 445187200, sha256: "e2020f323703477a5b21d7c2d282c403e371afb5962e79877e3033e73ba6f421"),
                File(path: "JointDecision.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "bc69ef031ed427e888b1f3889d13eb373655edd5ac9927de20b5dae281b636b7"),
                File(path: "JointDecision.mlmodelc/coremldata.bin", size: 534, sha256: "f56ded0404498e666ffcd84dda0c393924fc3581345ad03e41429ff560cb97b6"),
                File(path: "JointDecision.mlmodelc/metadata.json", size: 2936, sha256: "3044edab5e4ee331d37cef7100074653c944a0e58184ab618aab183a0e0707bc"),
                File(path: "JointDecision.mlmodelc/model.mil", size: 9723, sha256: "2cb084d7e0dc86ad3ddaa53a9631cdd5d97f19839218845b0e65ca065a4d1a5e"),
                File(path: "JointDecision.mlmodelc/weights/weight.bin", size: 12642764, sha256: "4e0e63d840032f7f07ddb1d64446051166281e5491bf22da8a945c41f6eedb3e"),
                File(path: "Preprocessor.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d"),
                File(path: "Preprocessor.mlmodelc/coremldata.bin", size: 486, sha256: "dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d"),
                File(path: "Preprocessor.mlmodelc/metadata.json", size: 2841, sha256: "2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf"),
                File(path: "Preprocessor.mlmodelc/model.mil", size: 28181, sha256: "4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93"),
                File(path: "Preprocessor.mlmodelc/weights/weight.bin", size: 491072, sha256: "129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea"),
                File(path: "config.json", size: 475, sha256: "97f19ecccd0fdc730d76fb918090fa8bc64bce8ea4ad43715d5e9c2c7350db66"),
                File(path: "parakeet_v3_vocab.json", size: 151122, sha256: "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
                File(path: "parakeet_vocab.json", size: 151122, sha256: "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
            ]),
        "FluidInference/silero-vad-coreml": Manifest(
            revision: "b419383c55c110e2c9271fa6ee0ea83d03c70d96",
            files: [
                File(path: "config.json", size: 2, sha256: "44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a"),
                File(path: "silero-vad-unified-256ms-v6.0.0.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "30945d54e32c3f15ec35dc6ee32128a27a6cdc03b0a12ffab04434069c49dfb5"),
                File(path: "silero-vad-unified-256ms-v6.0.0.mlmodelc/coremldata.bin", size: 625, sha256: "0c3063bd09ba71c26ede0308d7c33591d0770e971a3fcc603ccad7ba1e8fb88d"),
                File(path: "silero-vad-unified-256ms-v6.0.0.mlmodelc/metadata.json", size: 3335, sha256: "e00405801b86542dbb722a2ec2fff285e539836990f4fdc6aa321ce1105eb32c"),
                File(path: "silero-vad-unified-256ms-v6.0.0.mlmodelc/model.mil", size: 176918, sha256: "4f93e2b5920e851fbc0be1c21a2a76e170124467ed7b01125190aa32e795f8af"),
                File(path: "silero-vad-unified-256ms-v6.0.0.mlmodelc/weights/weight.bin", size: 882304, sha256: "853cf34740d3f5061f977ebe2976f7c921b064261c9c4753b3a1196f2dba42b4"),
            ]),
        "handy-computer/Qwen3-ASR-1.7B-gguf": Manifest(
            revision: "0e0a596e3959c3f3f2ab7d443a5b6f0f4a4bba6f",
            files: [
                File(path: "Qwen3-ASR-1.7B-Q8_0.gguf", size: 2185030624, sha256: "9a0d81792dfea2d5f278b8a63deb3ea6e02139ce42c2301f32ea19c4f77526b7"),
            ]),
        "handy-computer/whisper-base-gguf": Manifest(
            revision: "42fcd2077de47c36d779309e0e91b76ec620f56d",
            files: [
                File(path: "whisper-base-Q8_0.gguf", size: 84962880, sha256: "81c069428bc8a24551a8169cf31cf09bcfd9d4cf50389ae281323c9aa9648c81"),
            ]),
        "handy-computer/whisper-large-v3-gguf": Manifest(
            revision: "274ad1d1cf680b7ee53cc70f78461394cd3a344b",
            files: [
                File(path: "whisper-large-v3-Q8_0.gguf", size: 1668741440, sha256: "2fa1a5f179f8a511a53e2108db270aa4af3ce08cd976af4180e2854666bb4ba3"),
            ]),
        "handy-computer/whisper-large-v3-turbo-gguf": Manifest(
            revision: "18ada752005f5fddef499256f9a458d0b37a203a",
            files: [
                File(path: "whisper-large-v3-turbo-Q8_0.gguf", size: 886381728, sha256: "257aa7ec9121c22c167d5e2c49e3e76b4ba0e6e27ebc13074eba0a80f8190220"),
            ]),
        "handy-computer/whisper-medium-gguf": Manifest(
            revision: "60cfb00405a9a5bb85ee347ef93b68df7a311dc5",
            files: [
                File(path: "whisper-medium-Q8_0.gguf", size: 831538144, sha256: "09e6a65e7de377aa5b10bae24608bc6f8ca2ed04b3993ef10d4a02bcd9a82adf"),
            ]),
        "handy-computer/whisper-small-gguf": Manifest(
            revision: "4afdc7942ecf1997f359deae48a63506b062eac4",
            files: [
                File(path: "whisper-small-Q8_0.gguf", size: 269751136, sha256: "9b9c8811bbcc82a7766f0fb0925614bdacb0923b2cc630daeac17108b655b860"),
            ]),
        "handy-computer/whisper-tiny-gguf": Manifest(
            revision: "1bd61cda36bbd22c88fc5a33842498a6e1d30f45",
            files: [
                File(path: "whisper-tiny-Q8_0.gguf", size: 45981088, sha256: "325b9c7997cd1eff81ef709d55766565e71be696130cc3a3d444713798706834"),
            ]),
    ]
}
