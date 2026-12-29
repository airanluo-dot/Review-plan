"""Read synthetic component screenshots on hosted VMs without Vision support.

This offline, test-only helper has no application target or network client.
The native suite supplies only the image path, never the expected labels.
"""
import os
from pathlib import Path
import sys


def main():
    folder = Path(os.environ["REVIEWPLAN_COMPONENT_EVIDENCE"]).resolve(strict=True)
    image = Path(sys.argv[1])
    if (os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted'
            or not os.environ.get("REVIEW_PLAN_TEST_PROFILE") or folder.parts[-3:] != ('.evidence', 'Sync', 'components')
            or image.is_symlink() or image.suffix != '.png' or image.resolve(strict=True).parent != folder):
        raise SystemExit('Expected one synthetic component screenshot on a hosted worker')
    from rapidocr_onnxruntime import RapidOCR
    reader = RapidOCR(intra_op_num_threads=2, inter_op_num_threads=1, use_cls=False, det_limit_side_len=960)
    results, _ = reader(str(image))
    if not results:
        raise SystemExit("No text detected")
    print(" ".join(item[1] for item in results))


if __name__ == "__main__":
    main()
