# Geothermal Organic Rankine Cycle Thesis Code

MATLAB code accompanying Qingkai Zhang's 2026 M.S. thesis at California State
University, Long Beach, *Thermodynamic Analysis of Organic Rankine Cycles for
Geothermal Heat Recovery with Emphasis on Non-Classical Gas-Dynamic Effects*.

## Repository directory

| Directory | Contents |
| --- | --- |
| [chapter-5-orc/subcritical](chapter-5-orc/subcritical/) | Subcritical ORC, with and without an internal heat exchanger (IHE), including the water-cooled working-fluid screening. |
| [chapter-5-orc/unified](chapter-5-orc/unified/) | Unified subcritical and supercritical ORC models and the saved high-temperature screening run. |
| [chapter-6-gas-dynamics](chapter-6-gas-dynamics/) | Mixture sound speed and fundamental derivative along the turbine expansion path. |
| [appendix-c](appendix-c/) | Geothermal-only 46-working-fluid sweep used for Appendix C. |

## Code and thesis results

| MATLAB file | Role |
| --- | --- |
| [ORC_subcritical_parfor_IHE_comparison.m](chapter-5-orc/subcritical/ORC_subcritical_parfor_IHE_comparison.m) | Section 5.3.5 and Appendix B, Tables 32–33. The saved water-cooled run contains 92 results for 46 fluids with and without IHE. |
| [Subcritical_ORC_dP_yes_no_IHE_dP.mlx](chapter-5-orc/subcritical/Subcritical_ORC_dP_yes_no_IHE_dP.mlx) | Subcritical cases, including the C4F10 results in Table 15 and the D4 superheat sweep in Table 17. |
| [untitled4.mlx](chapter-5-orc/subcritical/untitled4.mlx) | Standalone D4 sweep at 0, 5, 10, and 15 K of superheat. The saved results match the D4 rows of Table 17. |
| [Air_cooled_Subcritical_ORC_dP_yes_no_IHE_dP.mlx](chapter-5-orc/subcritical/Air_cooled_Subcritical_ORC_dP_yes_no_IHE_dP.mlx) | Single-fluid R245fa air-cooled development case. The saved run uses 180 °C brine and an IHE. |
| [ORC_unified_sub_sup.mlx](chapter-5-orc/unified/ORC_unified_sub_sup.mlx) | Unified-model development notebook with saved R245fa cases. Its analysis sections can be run individually. |
| [unified_ORC_sub_super_multi_fluids.mlx](chapter-5-orc/unified/unified_ORC_sub_super_multi_fluids.mlx) | Section 5.6 and Tables 27–30. The saved toluene run covers 250–350 °C with and without IHE. |
| [HFRs_Model_two_phase_Gamma.mlx](chapter-6-gas-dynamics/HFRs_Model_two_phase_Gamma.mlx) | Hybrid HFRS model for the MDM example in Figures 42(a) and 43, including sound speed, the fundamental derivative, and its component derivative terms. |
| [HEM_Model.mlx](chapter-6-gas-dynamics/HEM_Model.mlx) | HEM sound-speed curve in Figure 42(b) and an MM equilibrium-model validation section. |
| [HFR_ORC_.mlx](chapter-6-gas-dynamics/HFR_ORC_.mlx) | Conventional HFRS sound-speed curve in Figure 42(c). |
| [Appendix_C_ORC_46_Fluid_Scan.m](appendix-c/Appendix_C_ORC_46_Fluid_Scan.m) | Section 5.5 and Appendix C, Tables 36–52. Searches subcritical and supercritical operating points for the 46-fluid geothermal-only cases. |

The saved inputs for Figure 42(a) are MDM and a 305 °C heat-source inlet.
The saved HEM and conventional HFRS cases for Figure 42(b–c) use MM and a
280 °C heat-source inlet. Use a common expansion path when comparing the
acoustic closures under identical conditions.

## MATLAB setup

- The live scripts were saved with MATLAB R2025a. Open `.mlx` files in MATLAB Live Editor.
- The scripts that use `parfor` require Parallel Computing Toolbox.
- Configure a MATLAB-compatible Python interpreter with `pyenv` and install CoolProp in that interpreter. REFPROP must be installed and available to CoolProp. The parallel workers must also be able to access these dependencies.

You can check REFPROP access from the MATLAB Command Window.

```matlab
pyenv
double(py.CoolProp.CoolProp.PropsSI('Pcrit', 'REFPROP::Propane'))
```

## Run the Appendix C sweep

From the repository root in MATLAB, run the script below.

```matlab
run(fullfile(pwd, 'appendix-c', 'Appendix_C_ORC_46_Fluid_Scan.m'))
```

The script evaluates 46 fluids at brine inlet temperatures of 80–240 °C in
10 °C steps, with and without IHE. It uses water cooling and the original
four-worker `parfor` pressure sweep. Each reported row is the maximum-net-power
point for a fluid, temperature, and IHE combination. The thesis reported
1,550 valid optimum rows out of 1,564 scheduled combinations.

MATLAB prints the output location at startup. The default location is a
per-run subfolder of `appendix-c/Appendix_C_results/` when the script directory
is writable.

| Output | Contents |
| --- | --- |
| `ORC_screening_results.csv` | Final table of valid optimum points, including state, pressure, turbine-inlet temperature, net power, thermal and exergy efficiencies, and specific equipment cost. |
| `ORC_screening_results_partial.csv` | Checkpoint of completed results, updated as the fluid loop advances. |

The final table also remains in the MATLAB workspace as `ResultsTable`.
