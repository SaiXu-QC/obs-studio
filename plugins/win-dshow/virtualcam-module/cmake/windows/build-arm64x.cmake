# Rebuilds the virtual camera module as an ARM64X hybrid image: recompiles the
# native ARM64 translation units with /arm64EC and merge-links both object sets.
# Invoked via cmake -P from build-arm64x.bat, which supplies the tool paths and
# directories as -D arguments. NATIVE_OBJ_DIR holds the native ARM64 .obj/.res
# and the *.tlog directory; WORK_DIR is the directory the native compile ran in.

cmake_minimum_required(VERSION 3.28)

# The tlog directory name carries an MSBuild hash, and MSBuild may shard the
# commands across CL.command.1.tlog, CL.command.2.tlog, ...
file(GLOB TLOGS "${NATIVE_OBJ_DIR}/*.tlog/CL.command.*.tlog")
if(NOT TLOGS)
  message(FATAL_ERROR "ARM64X: no CL.command tlog under ${NATIVE_OBJ_DIR}/*.tlog/")
endif()

file(MAKE_DIRECTORY "${EC_OBJ_DIR}")

set(_ec_objs "")
set(_compile_failed FALSE)
set(_obj_index 0)

foreach(_tlog IN LISTS TLOGS)
  file(STRINGS "${_tlog}" _tlog_lines ENCODING UTF-16LE)
  set(_pending_src "")

  # Each command is two logical lines: ^<source path> followed by the cl argument
  # string. Reusing those arguments keeps the EC compile in sync with the native one.
  foreach(_line IN LISTS _tlog_lines)
    string(REGEX REPLACE "^﻿" "" _line "${_line}")
    if(_line MATCHES "^\\^(.+)$")
      set(_pending_src "${CMAKE_MATCH_1}")
    elseif(NOT _pending_src STREQUAL "")
      # Index the object names, as sources from different directories can share a name.
      get_filename_component(_base "${_pending_src}" NAME_WE)
      set(_obj "${EC_OBJ_DIR}/${_obj_index}-${_base}.obj")
      math(EXPR _obj_index "${_obj_index}+1")

      # Drop the recorded /Fo and /Fd, overridden below. Their escaped trailing
      # backslash would also make separate_arguments() glue them together.
      string(REGEX REPLACE "/F[od]\"[^\"]*\"" "" _line "${_line}")

      separate_arguments(_args NATIVE_COMMAND "${_line}")
      execute_process(
        COMMAND "${CL}" /arm64EC ${_args} "/Fo${_obj}" "/Fd${EC_OBJ_DIR}/arm64ec-cl.pdb"
        WORKING_DIRECTORY "${WORK_DIR}"
        RESULT_VARIABLE _rc
        OUTPUT_VARIABLE _out
        ERROR_VARIABLE _err
      )
      if(NOT _rc EQUAL 0)
        message(WARNING "ARM64X: EC compile failed for ${_base}:\n${_out}\n${_err}")
        set(_compile_failed TRUE)
      else()
        list(APPEND _ec_objs "${_obj}")
      endif()
      set(_pending_src "")
    endif()
  endforeach()
endforeach()

if(_compile_failed)
  message(FATAL_ERROR "ARM64X: one or more ARM64EC compilations failed")
endif()

list(LENGTH _ec_objs _ec_count)
if(_ec_count EQUAL 0)
  message(FATAL_ERROR "ARM64X: no ARM64EC objects were produced")
endif()

file(GLOB _native_objs "${NATIVE_OBJ_DIR}/*.obj")
file(GLOB _native_res "${NATIVE_OBJ_DIR}/*.res")
list(LENGTH _native_objs _nat_count)
if(_nat_count EQUAL 0)
  message(FATAL_ERROR "ARM64X: no native ARM64 objects in ${NATIVE_OBJ_DIR}")
endif()
message(STATUS "ARM64X: linking ${_nat_count} native + ${_ec_count} EC objects")

separate_arguments(_libs NATIVE_COMMAND "${SYSTEM_LIBS}")

# Reusing the PDB the native link left behind makes the linker bump its age on
# every build, which changes the image and defeats /Brepro.
file(REMOVE "${OUT_PDB}")

# An ARM64X image carries one export table per view: /DEF populates the ARM64EC
# view, /defArm64Native the native one.
execute_process(
  COMMAND
    "${LINK}" /nologo /DLL /MACHINE:ARM64X /DEBUG /Brepro "/PDB:${OUT_PDB}" "/DEF:${DEF}" "/defArm64Native:${DEF}"
    "/OUT:${OUT_DLL}" ${_native_objs} ${_ec_objs} ${_native_res} ${_libs}
  RESULT_VARIABLE _link_rc
  OUTPUT_VARIABLE _link_out
  ERROR_VARIABLE _link_err
)
if(NOT _link_rc EQUAL 0)
  message(FATAL_ERROR "ARM64X: link failed:\n${_link_out}\n${_link_err}")
endif()

if(NOT EXISTS "${OUT_DLL}")
  message(FATAL_ERROR "ARM64X: link reported success but ${OUT_DLL} is missing")
endif()
if(NOT EXISTS "${OUT_PDB}")
  message(FATAL_ERROR "ARM64X: link reported success but ${OUT_PDB} is missing")
endif()
