"""AprilTag 36h11 images for the 3D field (ids 1-24): the 8x8-cell tag + a 1-cell white border, 160 px."""
import cv2, numpy as np, sys
out = sys.argv[1]
d = cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_APRILTAG_36h11)
for i in range(1, 25):
    m = cv2.aruco.generateImageMarker(d, i, 128, borderBits=1)   # 8 cells x 16 px
    m = cv2.copyMakeBorder(m, 16, 16, 16, 16, cv2.BORDER_CONSTANT, value=255)
    cv2.imwrite(f"{out}/tag36h11_{i}.png", m)
print("ok")
