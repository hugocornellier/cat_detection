import 'package:animal_detection/animal_detection.dart'
    show AnimalDetector, AnimalPoseModel;

import 'types.dart';

/// Cat face localizer (`full` and `faceOnly` modes).
const String catFaceLocalizerModelFile = 'cat_face_localizer.tflite';

/// Cat face landmark model of [CatLandmarkModel.full].
const String catFaceLandmarksFullModelFile = 'cat_face_landmarks_full.tflite';

/// Species mapping data file, still bundled as a package asset.
const String catSpeciesMappingAsset =
    'packages/cat_detection/assets/models/species_mapping.json';

/// File name of the face landmark model for [model].
String catLandmarkModelFile(CatLandmarkModel model) => switch (model) {
  CatLandmarkModel.full => catFaceLandmarksFullModelFile,
};

/// Whether [mode] runs the face pipeline (face localizer + face landmarks).
bool catModeNeedsFace(CatDetectionMode mode) =>
    mode == CatDetectionMode.full || mode == CatDetectionMode.faceOnly;

/// Whether [mode] runs the body pipeline (animal_detection's body detector,
/// species classifier and pose model).
bool catModeNeedsBody(CatDetectionMode mode) =>
    mode == CatDetectionMode.full || mode == CatDetectionMode.poseOnly;

/// Model files a detector with these settings loads, in load order: the face
/// localizer and face landmark model (face modes), then animal_detection's
/// body detector, species classifier and the pose model of [poseModel] (body
/// modes).
List<String> catModelFilesFor({
  CatDetectionMode mode = CatDetectionMode.full,
  AnimalPoseModel poseModel = AnimalPoseModel.rtmpose,
  CatLandmarkModel landmarkModel = CatLandmarkModel.full,
}) => [
  if (catModeNeedsFace(mode)) ...[
    catFaceLocalizerModelFile,
    catLandmarkModelFile(landmarkModel),
  ],
  if (catModeNeedsBody(mode))
    ...AnimalDetector.modelFilesFor(poseModel: poseModel),
];
