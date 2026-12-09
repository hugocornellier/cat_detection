import 'package:flutter/foundation.dart';

/// The text of this package's NOTICE file: the licences and credits of the
/// model files. A unit test checks that it equals the NOTICE file.
const String catModelNotice = r'''cat_detection
Copyright 2026 Hugo Cornellier

The Dart source code of this package is licensed under the MIT License.
See LICENSE. species_mapping.json is this package's own work under the same
licence.

The model files this package uses are not part of the pub.dev package. They
are downloaded or bundled by the app. Apps that bundle or download them must
keep the notices below and animal_detection's NOTICE.

--------------------------------------------------------------------------------
CAT FACE MODELS: CC BY-NC 4.0, NON-COMMERCIAL USE ONLY
--------------------------------------------------------------------------------

    cat_face_localizer.tflite
    cat_face_landmarks_full.tflite

These files are NOT covered by the MIT licence of this package. They are
trained model weights by Hugo Cornellier, licensed under Creative Commons
Attribution-NonCommercial 4.0 International (CC BY-NC 4.0):

    https://creativecommons.org/licenses/by-nc/4.0/

NON-COMMERCIAL USE ONLY.

They were trained on the CatFLW dataset, which is licensed CC BY-NC 4.0 by
its authors (Martvel et al., Tech4Animals Lab, University of Haifa). The
authors were asked directly how they wanted weights derived from their
annotations to be licensed. They asked for CC BY-NC 4.0, to remain consistent
with the non-commercial terms of the source data, and granted permission to
publish the weights on that basis. Commercial permission is not the package
author's alone to give. For commercial use, contact the dataset authors at the
Tech4Animals Lab, University of Haifa.

The backbones were initialised from ImageNet-pretrained Keras weights
(EfficientNetB2 for the localizer, MobileNetV3-Large for the landmark model).

Any use or redistribution of these weights must retain this notice and cite:

    Martvel, G., Farhat, N., Shimshoni, I., Zamansky, A. "CatFLW: Cat Facial Landmarks in the Wild Dataset." arXiv:2305.04232 (2023).
    Martvel, G., Shimshoni, I., Zamansky, A. "Automated Detection of Cat Facial Landmarks." International Journal of Computer Vision (2024).

    Dataset:       https://github.com/martvelge/CatFLW
    Kaggle:        https://www.kaggle.com/datasets/georgemartvel/catflw
    Hosted:        https://github.com/hugocornellier/cat_detection/releases/tag/models-v1
    Mirror:        https://huggingface.co/hugocornellier/cat_detection-models
                   (commit 8a96878b9b7e00bb1aa7268f3081a63c9f8184e0)
    Weights:       https://huggingface.co/hugocornellier/cat-face-landmarks
                   (revision 8404a7a9a98ba7752a48f55dfba0f957381ee775)
    Training code: https://github.com/hugocornellier/cat-face-landmarks-training
                   (commit 1376de3f536ef8ec65a6331292ecc7cb57352683, Apache License 2.0)

--------------------------------------------------------------------------------
MODELS USED FROM animal_detection
--------------------------------------------------------------------------------

In full and poseOnly modes this package also runs these animal_detection files,
downloaded from https://github.com/hugocornellier/animal_detection/releases/tag/models-v1.
Their full notices, including the BSD-3-Clause text for the species classifier,
are in animal_detection's NOTICE.

    superanimal_ssdlite_float16.tflite
    superanimal_rtmpose_s_float16.tflite
    superanimal_hrnet_w32_float16.tflite
        float16 TensorFlow Lite conversions of the SuperAnimal-Quadruped
        checkpoints of the Mathis Laboratory (https://huggingface.co/mwmathis/DeepLabCutModelZoo-SuperAnimal-Quadruped).
        "Modified MIT. Copyright 2023 by Mackenzie Mathis, Shaokai Ye, and
        contributors." Licensed for academic, non-commercial purposes only;
        non-transferable; "This software may not be used to harm any animal
        deliberately." Commercial licensing: Prof. Mackenzie W. Mathis
        (mackenzie@post.harvard.edu) and/or the EPFL TTO (tto@epfl.ch).
        Cite: Ye, S. et al. "SuperAnimal pretrained pose estimation models for
        behavioral analysis." Nature Communications 15, 5165 (2024).
        https://doi.org/10.1038/s41467-024-48792-2

    species_classifier_float16.tflite
        Conversion of torchvision MobileNet_V3_Small_Weights.IMAGENET1K_V1,
        BSD 3-Clause License, Copyright (c) Soumith Chintala 2016. Trained on
        ImageNet, whose terms of access may apply
        (https://image-net.org/download.php).
''';

bool _catModelNoticeRegistered = false;

/// Adds [catModelNotice] to Flutter's licence page (`showLicensePage`), once.
///
/// Flutter collects only a package's LICENSE file, and the model files are not
/// part of the package, so their notices are registered here, on the first
/// model load.
void registerCatModelNotice() {
  if (_catModelNoticeRegistered) return;
  _catModelNoticeRegistered = true;
  LicenseRegistry.addLicense(
    () => Stream<LicenseEntry>.value(
      const LicenseEntryWithLineBreaks([
        'cat_detection models',
      ], catModelNotice),
    ),
  );
}
