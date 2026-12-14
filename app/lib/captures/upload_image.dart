import 'capture_record.dart';

class UploadImage {
  const UploadImage({required this.relativePath, required this.image});

  final String relativePath;
  final ImageFacts image;

  Map<String, Object?> toJson() => {
    'relativePath': relativePath,
    'image': image.toJson(),
  };

  factory UploadImage.fromJson(Map<String, dynamic> json) => UploadImage(
    relativePath: json['relativePath'] as String,
    image: ImageFacts.fromJson(json['image'] as Map<String, dynamic>),
  );
}
