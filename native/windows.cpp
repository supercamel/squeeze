// Only the Windows shared-listener worker pool needs this binding.
#include <winsock2.h>
#include <windows.h>
#include <io.h>
#include <gio/gnetworking.h>
#include <gio/gwin32inputstream.h>
#include "sq-win.h"

namespace {
// Private pipe between copies of the same executable. No network decoding.
struct Transfer {
    WSAPROTOCOL_INFOW protocol;
    guint memory_mib;
    guint cpu_seconds;
};

void failed(GError **error, const char *operation, DWORD code) {
    g_set_error(error, G_IO_ERROR, G_IO_ERROR_FAILED, "%s failed (Windows error %lu)", operation, code);
}

bool constrain(const Transfer &packet, GError **error) {
    if (packet.memory_mib < 512 || packet.memory_mib > (G_MAXSIZE >> 20) || !packet.cpu_seconds) {
        g_set_error_literal(error, G_IO_ERROR, G_IO_ERROR_INVALID_ARGUMENT, "Invalid worker limits");
        return false;
    }
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION info{};
    // The worker is the only member. No breakaway permissions are granted.
    info.BasicLimitInformation.ActiveProcessLimit = 1;
    info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_PROCESS_MEMORY |
        JOB_OBJECT_LIMIT_PROCESS_TIME | JOB_OBJECT_LIMIT_ACTIVE_PROCESS;
    info.ProcessMemoryLimit = SIZE_T(packet.memory_mib) << 20;
    info.BasicLimitInformation.PerProcessUserTimeLimit.QuadPart = LONGLONG(packet.cpu_seconds) * 10000000;
    HANDLE job = CreateJobObjectW(nullptr, nullptr);
    if (!job) {
        failed(error, "CreateJobObject", GetLastError());
        return false;
    }
    bool ok = SetInformationJobObject(job, JobObjectExtendedLimitInformation, &info, sizeof info)
              && AssignProcessToJobObject(job, GetCurrentProcess());
    if (!ok) failed(error, "Applying worker job limits", GetLastError());
    // The association lasts until process exit. No KILL_ON_JOB_CLOSE flag.
    CloseHandle(job);
    return ok;
}
}

// Inspect our own primary token. Refuse startup on an unknown state.
// The deployment owner controls AppContainer creation and its grants.
gboolean sq_win_is_app_container(GError **error) {
    HANDLE token=nullptr;
    if (!OpenProcessToken(GetCurrentProcess(),TOKEN_QUERY,&token)) {
        failed(error,"OpenProcessToken",GetLastError());
        return FALSE;
    }
    DWORD enabled=0, size=0;
    BOOL ok=GetTokenInformation(token,TokenIsAppContainer,&enabled,sizeof enabled,&size);
    DWORD code=ok?ERROR_INVALID_DATA:GetLastError();
    CloseHandle(token);
    if (!ok || size!=sizeof enabled) {
        failed(error,"GetTokenInformation",code);
        return FALSE;
    }
    return enabled!=0;
}

GBytes *sq_win_duplicate(GSocket *listener, guint pid, guint memory_mib, guint cpu_seconds, GError **error) {
    Transfer packet{};
    packet.memory_mib = memory_mib;
    packet.cpu_seconds = cpu_seconds;
    if (WSADuplicateSocketW(g_socket_get_fd(listener), pid, &packet.protocol) == SOCKET_ERROR) {
        failed(error, "WSADuplicateSocket", WSAGetLastError());
        return nullptr;
    }
    return g_bytes_new(&packet, sizeof packet);
}

GInputStream *sq_win_control(GError **error) {
    HANDLE input = reinterpret_cast<HANDLE>(_get_osfhandle(0));
    if (GetFileType(input) != FILE_TYPE_PIPE) {
        g_set_error_literal(error, G_IO_ERROR, G_IO_ERROR_INVALID_ARGUMENT, "Expected a supervisor pipe");
        return nullptr;
    }
    return g_win32_input_stream_new(input, FALSE);
}

GSocket *sq_win_receive(GInputStream *control, GError **error) {
    Transfer packet{};
    gsize count = 0;
    if (!g_input_stream_read_all(control, &packet, sizeof packet, &count, nullptr, error)) return nullptr;
    if (count != sizeof packet) {
        g_set_error_literal(error, G_IO_ERROR, G_IO_ERROR_PARTIAL_INPUT, "Incomplete worker startup");
        return nullptr;
    }
    if (!constrain(packet, error)) return nullptr;
    g_networking_init();
    SOCKET fd = WSASocketW(FROM_PROTOCOL_INFO, FROM_PROTOCOL_INFO, FROM_PROTOCOL_INFO,
                          &packet.protocol, 0, WSA_FLAG_OVERLAPPED | WSA_FLAG_NO_HANDLE_INHERIT);
    if (fd == INVALID_SOCKET) {
        failed(error, "WSASocket", WSAGetLastError());
        return nullptr;
    }
    GSocket *socket = g_socket_new_from_fd(static_cast<gint>(fd), error);
    if (!socket) closesocket(fd);
    return socket;
}
