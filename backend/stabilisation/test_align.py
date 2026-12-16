from pathlib import Path
import warnings

import cv2
import numpy as np
import pytest
from PIL import Image

from align import RejectedAlignment, align, load_image, validate_geometry, warp_with_alpha


def textured_reference(seed: int = 42) -> np.ndarray:
    image = np.zeros((240, 320, 3), np.uint8)
    generator = np.random.default_rng(seed)
    for _ in range(180):
        x = int(generator.integers(12, 308))
        y = int(generator.integers(12, 228))
        radius = int(generator.integers(2, 7))
        colour = tuple(int(value) for value in generator.integers(60, 255, 3))
        cv2.circle(image, (x, y), radius, colour, -1)
    return image


def write_pair(folder: Path, reference: np.ndarray, source: np.ndarray) -> tuple[Path, Path]:
    reference_path = folder / "reference.jpg"
    source_path = folder / "source.jpg"
    Image.fromarray(reference).save(reference_path, quality=95)
    Image.fromarray(source).save(source_path, quality=95)
    return reference_path, source_path


def test_sift_similarity_aligns_a_known_shift_and_keeps_uncovered_pixels_transparent(tmp_path):
    reference = textured_reference()
    source = cv2.warpAffine(
        reference, np.float32([[1, 0, 9], [0, 1, -7]]), (320, 240)
    )
    reference_path, source_path = write_pair(tmp_path, reference, source)
    output_path = tmp_path / "aligned.png"

    result = align(reference_path, source_path, "sift_similarity", output_path)

    assert result["status"] == "succeeded"
    assert result["coverage"] > 0.85
    with Image.open(output_path) as output:
        rgba = np.asarray(output.convert("RGBA"))
    assert rgba.shape == (240, 320, 4)
    assert np.any(rgba[:, :, 3] == 0)
    valid = rgba[:, :, 3] == 255
    difference = np.abs(rgba[:, :, :3].astype(int) - reference.astype(int))
    assert np.median(difference[valid]) < 20


def test_ecc_rigid_accepts_a_small_known_shift(tmp_path):
    reference = textured_reference()
    source = cv2.warpAffine(
        reference, np.float32([[1, 0, 5], [0, 1, 4]]), (320, 240)
    )
    reference_path, source_path = write_pair(tmp_path, reference, source)

    result = align(reference_path, source_path, "ecc_rigid", tmp_path / "ecc.png")

    assert result["status"] == "succeeded"
    assert result["diagnostics"]["eccCorrelation"] > 0.5


@pytest.mark.parametrize("method", ["sift_similarity", "ecc_rigid", "sift_perspective"])
def test_alignment_preserves_full_reference_resolution_after_scaled_estimation(tmp_path, method):
    reference = cv2.resize(textured_reference(), (1600, 1200), interpolation=cv2.INTER_LINEAR)
    source = cv2.warpAffine(
        reference, np.float32([[1, 0, 25], [0, 1, -15]]), (1600, 1200)
    )
    reference_path, source_path = write_pair(tmp_path, reference, source)
    output_path = tmp_path / "aligned.png"

    result = align(reference_path, source_path, method, output_path)

    assert result["status"] == "succeeded"
    with Image.open(output_path) as output:
        aligned = np.asarray(output.convert("RGBA"))
    assert aligned.shape == (1200, 1600, 4)
    valid = aligned[:, :, 3] == 255
    difference = np.abs(aligned[:, :, :3].astype(int) - reference.astype(int))
    assert np.median(difference[valid]) < 20


def test_sift_perspective_accepts_a_mild_projective_change(tmp_path):
    reference = textured_reference()
    forward = cv2.getPerspectiveTransform(
        np.float32([[0, 0], [319, 0], [319, 239], [0, 239]]),
        np.float32([[6, 3], [315, 8], [311, 235], [8, 231]]),
    )
    source = cv2.warpPerspective(reference, forward, (320, 240))
    reference_path, source_path = write_pair(tmp_path, reference, source)

    result = align(
        reference_path, source_path, "sift_perspective", tmp_path / "perspective.png"
    )

    assert result["status"] == "succeeded"
    assert result["coverage"] > 0.75


def test_featureless_image_is_rejected_without_creating_an_output(tmp_path):
    blank = np.zeros((240, 320, 3), np.uint8)
    reference_path, source_path = write_pair(tmp_path, blank, blank)
    output_path = tmp_path / "aligned.png"

    result = align(reference_path, source_path, "sift_similarity", output_path)

    assert result == {"status": "rejected", "code": "insufficient_features"}
    assert not output_path.exists()


def test_oversized_decoded_image_is_rejected_before_output(tmp_path):
    oversized = np.zeros((5500, 5500, 3), np.uint8)
    reference_path, source_path = write_pair(tmp_path, oversized, oversized)
    output_path = tmp_path / "aligned.png"

    with warnings.catch_warnings():
        warnings.simplefilter("ignore", Image.DecompressionBombWarning)
        result = align(reference_path, source_path, "ecc_rigid", output_path)

    assert result == {"status": "rejected", "code": "image_too_large"}
    assert not output_path.exists()


def test_deployment_pixel_limit_downsizes_existing_large_reference(tmp_path, monkeypatch):
    reference = cv2.resize(textured_reference(), (2000, 1500))
    source = cv2.warpAffine(reference, np.float32([[1, 0, 8], [0, 1, -6]]),
                            (2000, 1500))
    reference_path, source_path = write_pair(tmp_path, reference, source)
    monkeypatch.setenv("STABILISATION_MAX_DECODED_PIXELS", "1500000")
    output_path = tmp_path / "aligned.png"

    result = align(reference_path, source_path, "sift_similarity", output_path)

    assert result["status"] == "succeeded"
    with Image.open(output_path) as output:
        assert output.width * output.height <= 1_500_000


def test_exif_orientation_is_applied_before_alignment(tmp_path):
    reference = textured_reference()
    stored = Image.fromarray(reference).transpose(Image.Transpose.ROTATE_90)
    exif = Image.Exif()
    exif[274] = 6
    reference_path = tmp_path / "oriented_reference.jpg"
    stored.save(reference_path, quality=95, exif=exif)
    logical = np.asarray(load_image(reference_path))
    assert logical.shape == reference.shape
    assert np.median(np.abs(logical.astype(int) - reference.astype(int))) < 5

    source_path = tmp_path / "source.jpg"
    Image.fromarray(cv2.warpAffine(reference, np.float32([[1, 0, 5], [0, 1, 4]]),
                                  (320, 240))).save(source_path, quality=95)
    result = align(reference_path, source_path, "sift_similarity", tmp_path / "aligned.png")
    assert result["status"] == "succeeded"


def test_similarity_handles_changed_lighting_and_local_occlusion(tmp_path):
    reference = textured_reference()
    changed = np.clip(reference.astype(np.float32) * 0.7 + 35, 0, 255).astype(np.uint8)
    source = cv2.warpAffine(changed, np.float32([[1, 0, 7], [0, 1, -5]]),
                            (320, 240))
    source[70:125, 130:190] = 30
    reference_path, source_path = write_pair(tmp_path, reference, source)

    result = align(reference_path, source_path, "sift_similarity", tmp_path / "aligned.png")

    assert result["status"] == "succeeded"
    assert result["diagnostics"]["inliers"] >= 8


@pytest.mark.parametrize("method", ["sift_similarity", "ecc_rigid", "sift_perspective"])
def test_unrelated_textured_photos_are_rejected(tmp_path, method):
    reference_path, source_path = write_pair(
        tmp_path, textured_reference(42), textured_reference(772)
    )
    output_path = tmp_path / "aligned.png"

    result = align(reference_path, source_path, method, output_path)

    assert result["status"] == "rejected"
    assert not output_path.exists()


def test_extreme_perspective_is_rejected():
    matrix = np.eye(3)
    matrix[2, 0] = -0.01

    with pytest.raises(RejectedAlignment, match="invalid_transform"):
        validate_geometry(matrix, (320, 240), (320, 240), perspective=True)


def test_output_limit_removes_oversized_derived_images(tmp_path, monkeypatch):
    reference = textured_reference()
    source = cv2.warpAffine(reference, np.float32([[1, 0, 5], [0, 1, 4]]),
                            (320, 240))
    reference_path, source_path = write_pair(tmp_path, reference, source)
    output_path = tmp_path / "aligned.png"
    monkeypatch.setattr("align.MAX_OUTPUT_BYTES", 10)

    result = align(reference_path, source_path, "sift_similarity", output_path)

    assert result == {"status": "rejected", "code": "output_too_large"}
    assert not output_path.exists()


def test_ecc_requires_most_of_the_reference_to_be_covered():
    source = textured_reference()
    matrix = np.float64([[1, 0, 100], [0, 1, 0], [0, 0, 1]])

    with pytest.raises(RejectedAlignment, match="insufficient_coverage"):
        warp_with_alpha(source, matrix, (320, 240), minimum_coverage=0.75)
