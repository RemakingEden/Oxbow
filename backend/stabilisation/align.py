"""Bounded source-to-reference registration for uploaded images."""

from __future__ import annotations

import argparse
import json
import math
import os
from pathlib import Path

import cv2
import numpy as np
from PIL import Image, ImageOps, UnidentifiedImageError

MAX_DECODED_PIXELS = 20_000_000
MAX_ESTIMATION_DIMENSION = 1400
MAX_OUTPUT_BYTES = 96 * 1024 * 1024
MIN_FEATURE_MATCHES = 12
MIN_RANSAC_INLIERS = 8
MIN_INLIER_RATIO = 0.25
MIN_INLIER_SPREAD = 0.02
MIN_ECC_CORRELATION = 0.5
MIN_VALID_COVERAGE = 0.2
MIN_ECC_VALID_COVERAGE = 0.75
RANSAC_THRESHOLD_PIXELS = 4.0
Image.MAX_IMAGE_PIXELS = MAX_DECODED_PIXELS


class RejectedAlignment(Exception):
    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


def load_image(path: Path) -> Image.Image:
    try:
        with Image.open(path) as opened:
            if opened.width * opened.height > MAX_DECODED_PIXELS:
                raise RejectedAlignment("image_too_large")
            max_pixels = int(os.environ.get("STABILISATION_MAX_DECODED_PIXELS", MAX_DECODED_PIXELS))
            if opened.width * opened.height > max_pixels:
                scale = math.sqrt(max_pixels / (opened.width * opened.height))
                target = (max(1, int(opened.width * scale)),
                          max(1, int(opened.height * scale)))
                opened.draft("RGB", target)
            opened.load()
            image = ImageOps.exif_transpose(opened).convert("RGB")
            if image.width * image.height > max_pixels:
                scale = math.sqrt(max_pixels / (image.width * image.height))
                image = image.resize((max(1, int(image.width * scale)),
                                      max(1, int(image.height * scale))),
                                     Image.Resampling.LANCZOS)
            return image
    except (UnidentifiedImageError, OSError, Image.DecompressionBombError):
        raise RejectedAlignment("invalid_image") from None


def scale_for_estimation(reference: Image.Image,
                         source: Image.Image) -> tuple[np.ndarray, np.ndarray]:
    scale = min(1.0, MAX_ESTIMATION_DIMENSION / max(*reference.size, *source.size))

    def resized(image: Image.Image) -> np.ndarray:
        dimensions = tuple(max(1, round(value * scale)) for value in image.size)
        if dimensions != image.size:
            image = image.resize(dimensions, Image.Resampling.LANCZOS)
        return np.asarray(image).copy()

    return resized(reference), resized(source)


def gray_canvas(image: np.ndarray, width: int, height: int) -> np.ndarray:
    canvas = np.zeros((height, width), np.uint8)
    image_height, image_width = image.shape[:2]
    canvas[:image_height, :image_width] = cv2.cvtColor(image, cv2.COLOR_RGB2GRAY)
    return canvas


def estimate_sift(reference: np.ndarray, source: np.ndarray, perspective: bool) -> tuple[np.ndarray, dict]:
    cv2.setRNGSeed(7)
    detector = cv2.SIFT_create(nfeatures=4000)
    reference_points, reference_descriptors = detector.detectAndCompute(reference, None)
    source_points, source_descriptors = detector.detectAndCompute(source, None)
    if reference_descriptors is None or source_descriptors is None:
        raise RejectedAlignment("insufficient_features")
    nearest_match_pairs = cv2.BFMatcher(cv2.NORM_L2).knnMatch(
        source_descriptors, reference_descriptors, k=2)
    matches = []
    for pair in nearest_match_pairs:
        if len(pair) != 2:
            continue
        closest_match, next_closest_match = pair
        if closest_match.distance < 0.75 * next_closest_match.distance:
            matches.append(closest_match)
    if len(matches) < MIN_FEATURE_MATCHES:
        raise RejectedAlignment("insufficient_features")
    source_coordinates = np.float64([source_points[match.queryIdx].pt for match in matches])
    reference_coordinates = np.float64([reference_points[match.trainIdx].pt for match in matches])
    if perspective:
        matrix, inliers = cv2.findHomography(source_coordinates, reference_coordinates,
                                             cv2.RANSAC, RANSAC_THRESHOLD_PIXELS,
                                             maxIters=2000, confidence=0.995)
    else:
        affine, inliers = cv2.estimateAffinePartial2D(source_coordinates, reference_coordinates,
                                                       method=cv2.RANSAC,
                                                       ransacReprojThreshold=RANSAC_THRESHOLD_PIXELS,
                                                       maxIters=2000, confidence=0.995,
                                                       refineIters=10)
        matrix = np.vstack((affine, [0, 0, 1])) if affine is not None else None
    if matrix is None or inliers is None:
        raise RejectedAlignment("unreliable_transform")
    selected = inliers.ravel().astype(bool)
    inlier_count = int(selected.sum())
    if inlier_count < MIN_RANSAC_INLIERS or inlier_count / len(matches) < MIN_INLIER_RATIO:
        raise RejectedAlignment("insufficient_matches")
    spread = cv2.contourArea(cv2.convexHull(reference_coordinates[selected].astype(np.float32)))
    spread /= reference.shape[0] * reference.shape[1]
    if spread < MIN_INLIER_SPREAD:
        raise RejectedAlignment("clustered_matches")
    return matrix, {"matches": len(matches), "inliers": inlier_count,
                    "inlierRatio": inlier_count / len(matches), "inlierSpread": float(spread)}


def estimate_ecc(reference: np.ndarray, source: np.ndarray) -> tuple[np.ndarray, dict]:
    reference_blurred = cv2.GaussianBlur(reference.astype(np.float32) / 255, (5, 5), 0)
    source_blurred = cv2.GaussianBlur(source.astype(np.float32) / 255, (5, 5), 0)
    criteria = (cv2.TERM_CRITERIA_COUNT | cv2.TERM_CRITERIA_EPS, 200, 1e-6)
    try:
        correlation, inverse = cv2.findTransformECC(reference_blurred, source_blurred,
                                                     np.eye(2, 3, dtype=np.float32),
                                                     cv2.MOTION_EUCLIDEAN, criteria, None, 5)
    except cv2.error:
        raise RejectedAlignment("ecc_no_convergence") from None
    if not math.isfinite(correlation) or correlation < MIN_ECC_CORRELATION:
        raise RejectedAlignment("low_correlation")
    return np.linalg.inv(np.vstack((inverse, [0, 0, 1]))), {"eccCorrelation": float(correlation)}


def validate_geometry(matrix: np.ndarray, source_size: tuple[int, int],
                      reference_size: tuple[int, int], perspective: bool) -> None:
    if matrix.shape != (3, 3) or not np.isfinite(matrix).all() or abs(np.linalg.det(matrix)) < 1e-9:
        raise RejectedAlignment("invalid_transform")
    source_width, source_height = source_size
    reference_width, reference_height = reference_size
    corners = np.float32([[0, 0], [source_width, 0], [source_width, source_height],
                          [0, source_height]]).reshape(-1, 1, 2)
    if np.min(corners.reshape(-1, 2) @ matrix[2, :2] + matrix[2, 2]) <= 1e-9:
        raise RejectedAlignment("invalid_transform")
    transformed = cv2.perspectiveTransform(corners, matrix).reshape(-1, 2)
    if not np.isfinite(transformed).all():
        raise RejectedAlignment("invalid_transform")
    centre = np.array([source_width / 2, source_height / 2, 1.0])
    mapped = matrix @ centre
    mapped = mapped[:2] / mapped[2]
    diagonal = math.hypot(reference_width, reference_height)
    if np.linalg.norm(mapped - centre[:2]) > 0.45 * diagonal:
        raise RejectedAlignment("extreme_translation")
    if perspective:
        affine_corners = cv2.transform(corners, matrix[:2, :].astype(np.float32)).reshape(-1, 2)
        if np.max(np.linalg.norm(transformed - affine_corners, axis=1)) > 0.65 * diagonal:
            raise RejectedAlignment("extreme_perspective")
    else:
        singular_values = np.linalg.svd(matrix[:2, :2], compute_uv=False)
        if np.max(np.abs(singular_values - 1)) > 0.4:
            raise RejectedAlignment("extreme_scale")
        rotation = math.degrees(math.atan2(matrix[1, 0], matrix[0, 0]))
        if abs(rotation) > 35:
            raise RejectedAlignment("extreme_rotation")


def warp_with_alpha(source: np.ndarray, matrix: np.ndarray,
                    reference_size: tuple[int, int],
                    minimum_coverage: float = MIN_VALID_COVERAGE) -> tuple[np.ndarray, float]:
    aligned = cv2.warpPerspective(source, matrix, reference_size,
                                  flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_CONSTANT)
    coverage_mask = cv2.warpPerspective(np.full(source.shape[:2], 255, np.uint8),
                                        matrix, reference_size, flags=cv2.INTER_LINEAR,
                                        borderMode=cv2.BORDER_CONSTANT)
    alpha = np.where(coverage_mask == 255, 255, 0).astype(np.uint8)
    coverage = float(np.mean(alpha == 255))
    if coverage < minimum_coverage:
        raise RejectedAlignment("insufficient_coverage")
    return np.dstack((aligned, alpha)), coverage


def scale_transform_to_originals(matrix: np.ndarray,
                                 estimated_reference_size: tuple[int, int],
                                 estimated_source_size: tuple[int, int],
                                 reference_size: tuple[int, int],
                                 source_size: tuple[int, int]) -> np.ndarray:
    reference_scale = np.diag((estimated_reference_size[0] / reference_size[0],
                               estimated_reference_size[1] / reference_size[1], 1.0))
    source_scale = np.diag((estimated_source_size[0] / source_size[0],
                            estimated_source_size[1] / source_size[1], 1.0))
    return np.linalg.inv(reference_scale) @ matrix @ source_scale


def align(reference_path: Path, source_path: Path, method: str, output_path: Path) -> dict:
    try:
        reference_image = load_image(reference_path)
        source_image = load_image(source_path)
        reference_for_estimation, source_for_estimation = scale_for_estimation(
            reference_image, source_image)
        width = max(reference_for_estimation.shape[1], source_for_estimation.shape[1])
        height = max(reference_for_estimation.shape[0], source_for_estimation.shape[0])
        reference_gray = gray_canvas(reference_for_estimation, width, height)
        source_gray = gray_canvas(source_for_estimation, width, height)
        if method == "sift_similarity":
            matrix, diagnostics = estimate_sift(reference_gray, source_gray, False)
        elif method == "sift_perspective":
            matrix, diagnostics = estimate_sift(reference_gray, source_gray, True)
        elif method == "ecc_rigid":
            matrix, diagnostics = estimate_ecc(reference_gray, source_gray)
        else:
            raise RejectedAlignment("unknown_method")
        estimated_reference_size = (reference_for_estimation.shape[1],
                                    reference_for_estimation.shape[0])
        estimated_source_size = (source_for_estimation.shape[1],
                                 source_for_estimation.shape[0])
        validate_geometry(matrix, estimated_source_size, estimated_reference_size,
                          method == "sift_perspective")
        matrix = scale_transform_to_originals(matrix, estimated_reference_size,
                                              estimated_source_size,
                                              reference_image.size, source_image.size)
        validate_geometry(matrix, source_image.size, reference_image.size,
                          method == "sift_perspective")
        minimum_coverage = (MIN_ECC_VALID_COVERAGE if method == "ecc_rigid"
                            else MIN_VALID_COVERAGE)
        output, coverage = warp_with_alpha(np.asarray(source_image), matrix,
                                           reference_image.size,
                                           minimum_coverage)
        with output_path.open("xb") as file:
            Image.fromarray(output).save(file, format="PNG")
        if output_path.stat().st_size > MAX_OUTPUT_BYTES:
            output_path.unlink()
            raise RejectedAlignment("output_too_large")
        return {"status": "succeeded", "coverage": coverage,
                "diagnostics": {**diagnostics, "matrix": matrix.tolist()}}
    except RejectedAlignment as error:
        return {"status": "rejected", "code": error.code}


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--reference", type=Path, required=True)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--method", required=True)
    parser.add_argument("--output", type=Path, required=True)
    arguments = parser.parse_args()
    print(json.dumps(align(arguments.reference, arguments.source, arguments.method,
                           arguments.output), allow_nan=False))


if __name__ == "__main__":
    main()
