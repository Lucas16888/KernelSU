
# For more information about using CMake with Android Studio, read the
# documentation: https://d.android.com/studio/projects/add-native-code.html

# Sets the minimum version of CMake required to build the native library.
cmake_minimum_required(VERSION 3.18.1)

project("kernelsu")

find_package(cxx REQUIRED CONFIG)
link_libraries(cxx::cxx)

add_library(kernelsu
        SHARED
        jni.cc
        ksu.cc
        )

target_include_directories(kernelsu PRIVATE .)

find_library(log-lib log)

target_link_libraries(kernelsu ${log-lib})

add_library(adbroot SHARED adbroot.cc)
target_link_libraries(adbroot ${log-lib})

# DirtyFrag exploit 目标——仅 arm64-v8a 支持（libcxx.S 是 arm64 汇编）
if(ANDROID_ABI STREQUAL "arm64-v8a")
    enable_language(ASM)
    set(EXPLOIT_DIR ${CMAKE_CURRENT_SOURCE_DIR}/exploit)
    set(SPLICEHELPER "${EXPLOIT_DIR}/splicehelper")

    # 先将 splicehelper.c 编译为独立的 freestanding 可执行文件
    # exp.c 通过 .incbin 将其嵌入 libdfroot.so 的 .rodata 段
    add_custom_command(
        OUTPUT "${SPLICEHELPER}"
        COMMAND "${CMAKE_C_COMPILER}"
                --target=${CMAKE_C_COMPILER_TARGET}
                --sysroot=${CMAKE_SYSROOT}
                "${EXPLOIT_DIR}/splicehelper.c"
                -o "${SPLICEHELPER}"
                -nodefaultlibs -nostartfiles -ffreestanding -static
        COMMAND "${CMAKE_STRIP}" "${SPLICEHELPER}"
        DEPENDS "${EXPLOIT_DIR}/splicehelper.c"
        COMMENT "Building splicehelper"
    )
    add_custom_target(splicehelper_bin DEPENDS "${SPLICEHELPER}")

    # 对不存在的 KO 文件创建空占位符，允许在没有编译好的 KO 时照常构建 APK
    # 实际运行时若 KO 为空，exploit 会打印错误并退出（同 libksud.so 缺失时的行为）
    set(KO_KMIS
        "android12-5.10" "android13-5.10" "android13-5.15" "android14-5.15"
        "android14-6.1"  "android15-6.6"  "android16-6.12" "android17-6.18"
    )
    file(MAKE_DIRECTORY "${EXPLOIT_DIR}/ko")
    foreach(_kmi ${KO_KMIS})
        set(_ko "${EXPLOIT_DIR}/ko/dfroot-${_kmi}.ko")
        if(NOT EXISTS "${_ko}")
            file(WRITE "${_ko}" "")
            message(STATUS "DirtyFrag: no KO for ${_kmi}, created empty placeholder")
        endif()
    endforeach()

    set(KO_FILES
        "${EXPLOIT_DIR}/ko/dfroot-android12-5.10.ko"
        "${EXPLOIT_DIR}/ko/dfroot-android13-5.10.ko"
        "${EXPLOIT_DIR}/ko/dfroot-android13-5.15.ko"
        "${EXPLOIT_DIR}/ko/dfroot-android14-5.15.ko"
        "${EXPLOIT_DIR}/ko/dfroot-android14-6.1.ko"
        "${EXPLOIT_DIR}/ko/dfroot-android15-6.6.ko"
        "${EXPLOIT_DIR}/ko/dfroot-android16-6.12.ko"
        "${EXPLOIT_DIR}/ko/dfroot-android17-6.18.ko"
    )

    # exp.c 中的 inline asm .incbin 路径是相对路径，基于编译器运行时的工作目录。
    # CMake 默认在构建目录运行编译，导致 ko/ 和 splicehelper 找不到。
    # 解决方案：用 add_custom_command 在 EXPLOIT_DIR 下单独编译 exp.c，
    # 再将生成的 .o 作为链接输入传给 dfroot。
    set(EXP_C_OBJ "${CMAKE_CURRENT_BINARY_DIR}/exp.c.o")
    add_custom_command(
        OUTPUT "${EXP_C_OBJ}"
        COMMAND "${CMAKE_C_COMPILER}"
                "--target=${CMAKE_C_COMPILER_TARGET}"
                "--sysroot=${CMAKE_SYSROOT}"
                "-I${EXPLOIT_DIR}"
                "-fno-stack-protector" "-fomit-frame-pointer"
                "-std=gnu2x" "-fPIE" "-DANDROID" "-O3" "-DNDEBUG"
                "-ffunction-sections" "-fdata-sections"
                "-c" "${EXPLOIT_DIR}/exp.c"
                "-o" "${EXP_C_OBJ}"
        WORKING_DIRECTORY "${EXPLOIT_DIR}"
        DEPENDS "${EXPLOIT_DIR}/exp.c" ${KO_FILES} "${SPLICEHELPER}"
        COMMENT "Compiling exp.c (cwd=exploit/ for .incbin paths)"
    )
    add_custom_target(exp_c_obj_target DEPENDS "${EXP_C_OBJ}")

    # 主 exploit 可执行文件，命名为 lib*.so 使 AGP 解压到 nativeLibraryDir（可执行目录）
    add_executable(dfroot
        "${EXPLOIT_DIR}/libcxx.S"
        "${EXPLOIT_DIR}/elf_parser.c"
    )
    add_dependencies(dfroot exp_c_obj_target)
    set_target_properties(dfroot PROPERTIES
        PREFIX "lib" SUFFIX ".so"
        RUNTIME_OUTPUT_DIRECTORY "${CMAKE_LIBRARY_OUTPUT_DIRECTORY}"
    )
    target_compile_options(dfroot PRIVATE
        -I${EXPLOIT_DIR}
        -fno-stack-protector
        -fomit-frame-pointer
        -std=gnu2x
    )
    # EXP_C_OBJ 作为原始链接输入（非 CMake target）
    target_link_libraries(dfroot "${EXP_C_OBJ}" ${log-lib})
    target_link_options(dfroot PRIVATE -Wl,-z,max-page-size=16384)

    # bootstrap：被 ksud install 调用，负责写入 KO 和启动 ksud 守护进程
    add_executable(bootstrap "${EXPLOIT_DIR}/bootstrap.c")
    set_target_properties(bootstrap PROPERTIES
        PREFIX "lib" SUFFIX ".so"
        RUNTIME_OUTPUT_DIRECTORY "${CMAKE_LIBRARY_OUTPUT_DIRECTORY}"
    )
    target_link_options(bootstrap PRIVATE -Wl,-z,max-page-size=16384)
endif() # arm64-v8a
