#pragma once
#include "tile.h"

class Workspace final : public QWidget {
public:
    Workspace(const QList<Profile> &workspace, CredentialStore &store);
};
