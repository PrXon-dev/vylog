import sys
from numba import cuda
print("avail", cuda.is_available())
if cuda.is_available():
    print(cuda.get_current_device().name)
