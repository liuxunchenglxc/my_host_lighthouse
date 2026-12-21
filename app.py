import subprocess

with open("enroll", "r") as f:
    enroll_code = f.read().strip()

subprocess.run(["bash", "setup.sh", enroll_code])