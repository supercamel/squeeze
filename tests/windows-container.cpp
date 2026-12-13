// Native Windows CI fixture. Give one disposable AppContainer read/execute
// access to an isolated copy of the example and its runtime, then remove it.
#define _WIN32_WINNT 0x0602
#include <windows.h>
#include <userenv.h>
#include <aclapi.h>
#include <filesystem>
#include <iostream>
#include <vector>

namespace fs=std::filesystem;

static void check(bool ok, const char *stage) {
    if (!ok) {
        std::cerr<<"Windows fixture failed at "<<stage<<" ("<<GetLastError()<<")\n";
        throw std::runtime_error(stage);
    }
}

static void run(const fs::path &dir, PSID sid) {
    EXPLICIT_ACCESSW rule{};
    rule.grfAccessPermissions=FILE_GENERIC_READ|FILE_GENERIC_EXECUTE;
    rule.grfAccessMode=GRANT_ACCESS;
    rule.grfInheritance=SUB_CONTAINERS_AND_OBJECTS_INHERIT;
    BuildTrusteeWithSidW(&rule.Trustee,sid);
    auto path=dir.wstring();
    PACL old_acl=nullptr,next=nullptr;
    PSECURITY_DESCRIPTOR sd=nullptr;
    check(GetNamedSecurityInfoW(path.data(),SE_FILE_OBJECT,DACL_SECURITY_INFORMATION,
        nullptr,nullptr,&old_acl,nullptr,&sd)==ERROR_SUCCESS,"read temporary ACL");
    check(SetEntriesInAclW(1,&rule,old_acl,&next)==ERROR_SUCCESS,"prepare read-only grant");
    auto rc=SetNamedSecurityInfoW(path.data(),SE_FILE_OBJECT,DACL_SECURITY_INFORMATION,
        nullptr,nullptr,next,nullptr);
    LocalFree(next);
    LocalFree(sd);
    check(rc==ERROR_SUCCESS,"apply temporary ACL");
    fs::copy("build/windows/runtime",dir/"runtime",fs::copy_options::recursive);
    for (auto name:{"SqWin-1.0.typelib","libsqwin.dll"})
        fs::copy_file(fs::path("build/windows")/name,dir/"runtime"/name);
    fs::copy("src",dir/"src",fs::copy_options::recursive);
    fs::copy_file("squeeze.nut",dir/"squeeze.nut");
    fs::create_directories(dir/"examples/04-workers/apps");
    for (auto name:{"strict.nut","bulletin.txt"})
        fs::copy_file(fs::path("examples/04-workers/apps")/name,dir/"examples/04-workers/apps"/name);
    fs::create_directory(dir/"tests");
    fs::copy_file("tests/windows-containment.nut",dir/"tests/windows-containment.nut");
    auto bin=(dir/"runtime").wstring();
    check(SetEnvironmentVariableW(L"PATH",(bin+L";C:\\Windows\\System32").c_str()) &&
          SetEnvironmentVariableW(L"GI_TYPELIB_PATH",(bin+L";"+bin+L"\\girepository-1.0").c_str()) &&
          SetEnvironmentVariableW(L"GIO_MODULE_DIR",(bin+L"\\modules").c_str()),"runtime paths");

    SIZE_T size=0;
    InitializeProcThreadAttributeList(nullptr,1,0,&size);
    check(size>0,"attribute storage");
    std::vector<BYTE> storage(size);
    STARTUPINFOEXW si{};
    si.StartupInfo.cb=sizeof(si);
    si.lpAttributeList=reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
    check(InitializeProcThreadAttributeList(si.lpAttributeList,1,0,&size),"attributes");
    SECURITY_CAPABILITIES caps{};
    caps.AppContainerSid=sid;
    check(UpdateProcThreadAttribute(si.lpAttributeList,0,PROC_THREAD_ATTRIBUTE_SECURITY_CAPABILITIES,
        &caps,sizeof(caps),nullptr,nullptr),"AppContainer");
    auto exe=bin+L"\\sqgi.exe";
    auto cmd=L"\""+exe+L"\" tests\\windows-containment.nut contained";
    PROCESS_INFORMATION pi{};
    check(CreateProcessW(exe.c_str(),cmd.data(),nullptr,nullptr,FALSE,
        EXTENDED_STARTUPINFO_PRESENT,nullptr,dir.c_str(),&si.StartupInfo,&pi),"launch");
    DeleteProcThreadAttributeList(si.lpAttributeList);
    CloseHandle(pi.hThread);
    DWORD result=1;
    if (WaitForSingleObject(pi.hProcess,45000)==WAIT_TIMEOUT) {
        TerminateProcess(pi.hProcess,1);
        WaitForSingleObject(pi.hProcess,5000);
    }
    bool ok=GetExitCodeProcess(pi.hProcess,&result);
    CloseHandle(pi.hProcess);
    std::cout<<"AppContainer test exit code "<<result<<"\n";
    check(ok && !result,"worker readiness");
}

int main() {
    const auto name=L"Squeeze.Test."+std::to_wstring(GetCurrentProcessId())+
                    L"."+std::to_wstring(GetTickCount64());
    auto dir=fs::temp_directory_path()/name;
    if (!fs::create_directory(dir)) return 1;
    PSID sid=nullptr;
    int rc=1;
    if (SUCCEEDED(CreateAppContainerProfile(name.c_str(),name.c_str(),name.c_str(),nullptr,0,&sid))) {
        try { run(dir,sid); rc=0; }
        catch (const std::exception &e) { std::cerr<<e.what()<<"\n"; }
        FreeSid(sid);
        if (FAILED(DeleteAppContainerProfile(name.c_str()))) rc=1;
    } else std::cerr<<"Cannot create temporary AppContainer\n";
    fs::remove_all(dir);
    return rc;
}
