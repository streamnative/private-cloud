#!/usr/bin/env python3
"""Refresh the chart's runner pins from stable releases on Docker Hub."""
import hashlib
import json
from pathlib import Path
import re
import subprocess

VALUES = Path(__file__).resolve().parents[1] / "charts/sn-operator/values.yaml"
VERSION = r"v?[0-9]+\.[0-9]+\.[0-9]+"
PIN = re.compile(
    rf"^  (genericBase|genericPython|genericNode|snJava|agentTrigger): "
    rf"(streamnative/[a-z0-9-]+):({VERSION})@(sha256:[a-f0-9]{{64}})$",
    re.MULTILINE,
)


def fetch(url, *headers):
    args = ["curl", "-fsS", "--retry", "3", "--max-time", "45"]
    for header in headers:
        args.extend(["-H", header])
    response = subprocess.run([*args, url], stdout=subprocess.PIPE)
    if response.returncode:
        raise RuntimeError(f"Request failed for {url}")
    return response.stdout


def version(tag):
    return tuple(map(int, tag.lstrip("v").split(".")))


def resolve(repo, current, digest):
    tags = json.loads(fetch(f"https://hub.docker.com/v2/repositories/{repo}/tags?page_size=100"))
    stable = [t for t in tags["results"] if re.fullmatch(VERSION, t["name"])]
    if not stable:
        raise ValueError(f"No stable tags found for {repo}")
    newest = max(stable, key=lambda t: version(t["name"]))
    tag = newest["name"]
    if version(tag) < version(current):
        raise ValueError(f"{repo} would go backwards from {current} to {tag}")
    if version(tag) == version(current) and newest["digest"] != digest:
        raise ValueError(f"{repo}:{tag} changed digest and requires manual review")
    if not any(i["os"] == "linux" and i["architecture"] == "amd64" for i in newest["images"]):
        raise ValueError(f"{repo}:{tag} lacks a linux/amd64 image")

    token = json.loads(fetch(
        f"https://auth.docker.io/token?service=registry.docker.io&scope=repository:{repo}:pull"
    ))["token"]
    manifest = fetch(
        f"https://registry-1.docker.io/v2/{repo}/manifests/{tag}",
        f"Authorization: Bearer {token}",
        "Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, "
        "application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json",
    )
    verified = "sha256:" + hashlib.sha256(manifest).hexdigest()
    if newest["digest"] != verified:
        raise ValueError(f"Manifest digest mismatch for {repo}:{tag}")
    return tag, verified


def main():
    original = VALUES.read_text()
    pins = PIN.findall(original)
    if len(pins) != 5 or len({p[0] for p in pins}) != 5:
        raise ValueError("Expected five versioned runner pins")
    updated = original
    generic_versions = set()
    for key, repo, current, digest in pins:
        tag, verified = resolve(repo, current, digest)
        if key.startswith("generic"):
            generic_versions.add(tag)
        updated = updated.replace(f"  {key}: {repo}:{current}@{digest}\n",
                                  f"  {key}: {repo}:{tag}@{verified}\n")
    if len(generic_versions) != 1:
        raise ValueError("Wait for all three Generic runner images to publish the same version")
    if updated != original:
        VALUES.write_text(updated)


if __name__ == "__main__":
    main()
