/*
 *  Copyright (C) 2026 Team Kodi
 *  This file is part of Kodi - https://kodi.tv
 *
 *  SPDX-License-Identifier: GPL-2.0-or-later
 *  See LICENSES/README.md for more information.
 */

#pragma once

#include <map>
#include <optional>
#include <string>

class CFileItem;

namespace KODI::DARWIN
{

/*!
 * \brief FairPlay Streaming license configuration of a playable item.
 *
 * Read from the "com.apple.fps" entry of the "inputstream.adaptive.drm" item
 * property, so add-ons describe FairPlay the same way as any other key system.
 */
struct FairPlayConfig
{
  std::string licenseUrl;
  std::map<std::string, std::string> licenseHeaders;
  //! Application certificate (DER). Fetched from certificateUrl when empty.
  std::string certificate;
  std::string certificateUrl;
  bool base64Request{false};
  bool base64Response{false};

  static std::optional<FairPlayConfig> FromItem(const CFileItem& item);
  static std::optional<FairPlayConfig> FromDrmProperty(const std::string& json);

  /*!
   * \brief Exchange a server playback context (SPC) for a content key context (CKC).
   */
  bool RequestLicense(const std::string& spc, std::string& ckc) const;

  /*!
   * \brief Get the application certificate, downloading it if needed.
   */
  bool LoadCertificate();
};

/*!
 * \brief Parse "name=value&name2=value2" with URL encoded values.
 */
std::map<std::string, std::string> ParseHeaderString(const std::string& headers);

} // namespace KODI::DARWIN
