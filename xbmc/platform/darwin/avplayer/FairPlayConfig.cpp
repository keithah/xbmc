/*
 *  Copyright (C) 2026 Team Kodi
 *  This file is part of Kodi - https://kodi.tv
 *
 *  SPDX-License-Identifier: GPL-2.0-or-later
 *  See LICENSES/README.md for more information.
 */

#include "FairPlayConfig.h"

#include "FileItem.h"
#include "URL.h"
#include "filesystem/CurlFile.h"
#include "utils/Base64.h"
#include "utils/JSONVariantParser.h"
#include "utils/StringUtils.h"
#include "utils/Variant.h"
#include "utils/log.h"

namespace
{
constexpr const char* PROP_DRM = "inputstream.adaptive.drm";
constexpr const char* KEY_SYSTEM_PREFIX = "com.apple.fps";
} // namespace

namespace KODI::DARWIN
{

std::map<std::string, std::string> ParseHeaderString(const std::string& headers)
{
  std::map<std::string, std::string> result;
  for (const std::string& header : StringUtils::Split(headers, '&'))
  {
    const size_t pos = header.find('=');
    if (pos == std::string::npos || pos == 0)
      continue;
    std::string name = header.substr(0, pos);
    result[StringUtils::Trim(name)] = CURL::Decode(header.substr(pos + 1));
  }
  return result;
}

std::optional<FairPlayConfig> FairPlayConfig::FromItem(const CFileItem& item)
{
  if (!item.HasProperty(PROP_DRM))
    return std::nullopt;
  return FromDrmProperty(item.GetProperty(PROP_DRM).asString());
}

std::optional<FairPlayConfig> FairPlayConfig::FromDrmProperty(const std::string& json)
{
  CVariant data;
  if (!CJSONVariantParser::Parse(json, data) || !data.isObject())
    return std::nullopt;

  for (auto it = data.begin_map(); it != data.end_map(); ++it)
  {
    if (!StringUtils::StartsWith(it->first, KEY_SYSTEM_PREFIX) || !it->second.isObject())
      continue;

    const CVariant& license = it->second["license"];
    FairPlayConfig config;
    config.licenseUrl = license["server_url"].asString();
    config.licenseHeaders = ParseHeaderString(license["req_headers"].asString());
    config.certificate = Base64::Decode(license["server_certificate"].asString());
    config.certificateUrl = license["server_certificate_url"].asString();
    config.base64Request = license["wrapper"].asString() == "base64";
    config.base64Response = license["unwrapper"].asString() == "base64";

    if (config.licenseUrl.empty() || (config.certificate.empty() && config.certificateUrl.empty()))
    {
      CLog::Log(LOGERROR,
                "FairPlayConfig: \"{}\" needs license server_url and "
                "server_certificate or server_certificate_url",
                it->first);
      return std::nullopt;
    }
    return config;
  }
  return std::nullopt;
}

bool FairPlayConfig::LoadCertificate()
{
  if (!certificate.empty())
    return true;

  XFILE::CCurlFile curl;
  if (!curl.Get(certificateUrl, certificate) || certificate.empty())
  {
    CLog::Log(LOGERROR, "FairPlayConfig: unable to download the application certificate");
    certificate.clear();
    return false;
  }
  return true;
}

bool FairPlayConfig::RequestLicense(const std::string& spc, std::string& ckc) const
{
  XFILE::CCurlFile curl;
  curl.SetMimeType("application/octet-stream");
  for (const auto& [name, value] : licenseHeaders)
    curl.SetRequestHeader(name, value);

  std::string response;
  if (!curl.Post(licenseUrl, base64Request ? Base64::Encode(spc) : spc, response) ||
      response.empty())
  {
    CLog::Log(LOGERROR, "FairPlayConfig: license request failed");
    return false;
  }

  ckc = base64Response ? Base64::Decode(StringUtils::Trim(response)) : response;
  return !ckc.empty();
}

} // namespace KODI::DARWIN
