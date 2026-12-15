"! Test fixture for ZDZ_REMOTE_SRC_COMPARE - do not change
INTERFACE zif_dz_t_intf
  PUBLIC .
  METHODS run RETURNING VALUE(rv_text) TYPE string.
ENDINTERFACE.
